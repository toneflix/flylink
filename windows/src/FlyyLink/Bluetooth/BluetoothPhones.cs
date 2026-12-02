using System.Runtime.InteropServices;
using FlyyLink.Core;
using Windows.Devices.Bluetooth;
using Windows.Devices.Enumeration;

namespace FlyyLink.Bluetooth;

/// Finds iPhones paired with this PC over Bluetooth and links each one: notifications over Bluetooth LE, calls over
/// hands-free and texts over the message profile. Each iPhone becomes one `BluetoothPhone` for the app to add.
internal sealed class BluetoothPhones(string ownId, string ownName, string textsFolder) : IDisposable
{
    /// How often to look for phones and reconnect what dropped.
    private static readonly TimeSpan CheckEvery = TimeSpan.FromSeconds(30);

    private readonly PhoneBeacon beacon = new(ownId, ownName);
    private readonly MapNotificationListener textNotifications = new();
    private readonly Dictionary<string, LinkedPhone> phones = [];
    private readonly HashSet<string> unpaired = [];
    private readonly object gate = new();
    private readonly CancellationTokenSource stop = new();
    private int checking;

    /// Called on a background thread with an iPhone to add as a device. It is called again after the phone's old
    /// link closed and it came back.
    public Action<BluetoothPhone>? OnPhone { get; set; }

    public void Start()
    {
        beacon.OnPhone = id => _ = LinkNotificationsAsync(id);
        _ = beacon.StartAsync();
        _ = textNotifications.StartAsync();
        _ = Task.Run(LoopAsync);
    }

    public void Dispose()
    {
        stop.Cancel();
        beacon.Dispose();
        textNotifications.Dispose();

        List<LinkedPhone> all;
        lock (gate)
        {
            all = [.. phones.Values];
            phones.Clear();
        }

        foreach (var phone in all) phone.Dispose();
    }

    /// iPhones are named "iPhone" by default; another name counts once that phone has shown it offers ANCS.
    private static bool LooksLikeIPhone(string name) => name.Contains("iPhone", StringComparison.OrdinalIgnoreCase);

    private static string KeyFor(ulong address) => address.ToString("X12");

    private async Task LoopAsync()
    {
        while (!stop.IsCancellationRequested)
        {
            try
            {
                await CheckAsync();

                List<LinkedPhone> all;
                lock (gate) all = [.. phones.Values];
                foreach (var phone in all) _ = phone.CheckTextsAsync();
            }
            catch (Exception e)
            {
                System.Diagnostics.Debug.WriteLine($"iPhone check failed: {e.Message}");
            }

            try
            {
                await Task.Delay(CheckEvery, stop.Token);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    /// Links paired iPhones over classic Bluetooth, and over Bluetooth LE when the phone is already bonded there.
    private async Task CheckAsync()
    {
        if (Interlocked.Exchange(ref checking, 1) == 1) return;

        try
        {
            var seen = new HashSet<string>();
            foreach (var info in await DeviceInformation.FindAllAsync(BluetoothDevice.GetDeviceSelectorFromPairingState(true)))
            {
                using var device = await BluetoothDevice.FromIdAsync(info.Id);
                if (device is null || device.ClassOfDevice.MajorClass != BluetoothMajorClass.Phone) continue;

                var key = KeyFor(device.BluetoothAddress);
                seen.Add(key);
                if (!LooksLikeIPhone(device.Name) && Named(device.Name)?.HasNotifications != true) continue;

                if (Phone(key, device.Name) is LinkedPhone phone) await phone.LinkClassicAsync(info.Id);
            }

            foreach (var info in await DeviceInformation.FindAllAsync(BluetoothLEDevice.GetDeviceSelectorFromPairingState(true)))
            {
                seen.Add(info.Id);
                using (var paired = await BluetoothLEDevice.FromIdAsync(info.Id))
                {
                    if (paired is not null) seen.Add(KeyFor(paired.BluetoothAddress));
                }

                if (!LooksLikeIPhone(info.Name)) continue;

                await LinkNotificationsAsync(info.Id);
            }

            // A phone unpaired in the app links again once Windows pairs it anew.
            lock (gate) unpaired.IntersectWith(seen);
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException)
        {
            // Bluetooth is off or missing.
        }
        finally
        {
            Volatile.Write(ref checking, 0);
        }
    }

    /// Reaches the notifications of the phone with this Bluetooth LE id, such as one that just connected to the beacon.
    private async Task LinkNotificationsAsync(string id)
    {
        BluetoothLEDevice? device = null;
        try
        {
            device = await BluetoothLEDevice.FromIdAsync(id);
            if (device is null) return;

            var phone = ForNotifications(device);
            if (phone is null || !phone.NeedsNotifications || !await AncsLink.OffersAncsAsync(device)) return;

            await phone.LinkNotificationsAsync(device);
            device = null;
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException or ArgumentException)
        {
            System.Diagnostics.Debug.WriteLine($"Could not reach the iPhone over Bluetooth LE: {e.Message}");
        }
        finally
        {
            device?.Dispose();
        }
    }

    /// The phone a Bluetooth LE device belongs to: by address, else the one phone with its name, else a new one.
    private LinkedPhone? ForNotifications(BluetoothLEDevice device)
    {
        var key = KeyFor(device.BluetoothAddress);
        lock (gate)
        {
            if (phones.TryGetValue(key, out var same)) return same;
        }

        return Named(device.Name) ?? Phone(key, device.Name);
    }

    private LinkedPhone? Named(string name)
    {
        lock (gate)
        {
            var matches = phones.Values.Where(p => string.Equals(p.Name, name, StringComparison.OrdinalIgnoreCase)).Take(2).ToList();

            return matches.Count == 1 ? matches[0] : null;
        }
    }

    /// The linked phone with this key, created on first sight. Null once stopped, or for one unpaired in the app.
    private LinkedPhone? Phone(string key, string name)
    {
        lock (gate)
        {
            if (stop.IsCancellationRequested || unpaired.Contains(key)) return null;
            if (phones.TryGetValue(key, out var existing)) return existing;

            var archive = new TextArchive(Path.Combine(textsFolder, BluetoothPhone.IdFor(key) + ".json"));
            var phone = new LinkedPhone(key, name, archive, textNotifications) { OnOpened = Opened, OnUnpaired = () => Unpaired(key) };
            phones[key] = phone;

            return phone;
        }
    }

    private void Opened(BluetoothPhone phone) => OnPhone?.Invoke(phone);

    private void Unpaired(string key)
    {
        LinkedPhone? phone;
        lock (gate)
        {
            phones.Remove(key, out phone);
            if (phone is not null) unpaired.UnionWith(phone.PairingIds.Append(key));
        }

        phone?.Forget();
    }
}

/// One iPhone and its three Bluetooth links. A `BluetoothPhone` is open while any link is up.
internal sealed class LinkedPhone(string key, string name, TextArchive archive, MapNotificationListener textNotifications) : IDisposable
{
    private readonly object gate = new();
    private BluetoothPhone? phone;
    private AncsLink? notifications;
    private HandsFreeLink? calls;
    private MapLink? texts;
    private string? classicId;
    private string? leId;
    private bool announced;
    private bool linkingNotifications;
    private bool linkingClassic;
    private int opening;

    public string Name => name;

    public Action<BluetoothPhone>? OnOpened { get; set; }

    public Action? OnUnpaired { get; set; }

    public bool HasNotifications
    {
        get
        {
            lock (gate) return notifications is not null;
        }
    }

    public bool NeedsNotifications
    {
        get
        {
            lock (gate) return notifications is null && !linkingNotifications;
        }
    }

    /// The Windows ids of the phone's Bluetooth pairings.
    public IEnumerable<string> PairingIds
    {
        get
        {
            lock (gate) return new[] { classicId, leId }.OfType<string>().ToList();
        }
    }

    /// Connects calls and texts over classic Bluetooth, where they aren't connected yet.
    public async Task LinkClassicAsync(string id)
    {
        bool needsCalls;
        bool needsTexts;
        lock (gate)
        {
            classicId = id;
            needsCalls = calls is null;
            needsTexts = texts is null;
            if (linkingClassic || (!needsCalls && !needsTexts)) return;

            linkingClassic = true;
            opening++;
        }

        try
        {
            using var device = await BluetoothDevice.FromIdAsync(id);
            if (device is null) return;

            var current = Current();
            if (needsCalls)
            {
                HandsFreeLink? created = null;
                created = await HandsFreeLink.OpenAsync(device, current, Configure, () => Dropped(created));
                if (created is not null) Keep(current, created, () => calls = created);
            }

            if (needsTexts)
            {
                MapLink? created = null;
                created = await MapLink.OpenAsync(device, current, archive, textNotifications, () => Dropped(created));
                if (created is not null) Keep(current, created, () => texts = created);
            }
        }
        finally
        {
            lock (gate)
            {
                linkingClassic = false;
                opening--;
            }

            CloseIfIdle();
        }
    }

    /// Reaches the phone's notifications. Takes ownership of `device`.
    public async Task LinkNotificationsAsync(BluetoothLEDevice device)
    {
        lock (gate)
        {
            if (notifications is not null || linkingNotifications)
            {
                device.Dispose();
                return;
            }

            leId = device.DeviceId;
            linkingNotifications = true;
            opening++;
        }

        try
        {
            var current = Current();
            AncsLink? created = null;
            created = await AncsLink.OpenAsync(device, current, Configure, () => Dropped(created));
            if (created is null) device.Dispose();
            else Keep(current, created, () => notifications = created);
        }
        finally
        {
            lock (gate)
            {
                linkingNotifications = false;
                opening--;
            }

            CloseIfIdle();
        }
    }

    public Task CheckTextsAsync()
    {
        MapLink? link;
        lock (gate) link = texts;

        return link?.CheckAsync() ?? Task.CompletedTask;
    }

    /// Unpaired in the app: drops the links and removes the Windows Bluetooth pairing so it doesn't link again.
    public void Forget()
    {
        var ids = PairingIds.ToList();

        Dispose();
        foreach (var id in ids) _ = UnpairAsync(id);
    }

    public void Dispose()
    {
        AncsLink? a;
        HandsFreeLink? h;
        MapLink? m;
        BluetoothPhone? p;
        lock (gate)
        {
            (a, h, m, p) = (notifications, calls, texts, phone);
            (notifications, calls, texts, phone) = (null, null, null, null);
        }

        a?.Dispose();
        h?.Dispose();
        m?.Dispose();
        p?.Close();
    }

    private static async Task UnpairAsync(string id)
    {
        try
        {
            var info = await DeviceInformation.CreateFromIdAsync(id);
            if (info.Pairing.IsPaired) await info.Pairing.UnpairAsync();
        }
        catch (Exception e) when (e is COMException or ArgumentException)
        {
            System.Diagnostics.Debug.WriteLine($"Could not remove the Bluetooth pairing: {e.Message}");
        }
    }

    private void Configure(HandsFreeCalls hands) => hands.CallerName = () =>
    {
        AncsLink? link;
        lock (gate) link = notifications;

        return link?.Notifications.CallerName;
    };

    private void Configure(AncsNotifications ancs) => ancs.CallsElsewhere = () =>
    {
        HandsFreeLink? link;
        lock (gate) link = calls;

        return link?.Calls.IsReady == true;
    };

    /// Stores a link that just opened, unless it already dropped or its phone closed meanwhile, then announces the phone.
    private void Keep(BluetoothPhone current, IDisposable link, Action store)
    {
        bool kept;
        lock (gate)
        {
            kept = phone == current && current.IsOpen && !IsClosed(link);
            if (kept) store();
        }

        if (kept) Announce();
        else link.Dispose();
    }

    private static bool IsClosed(IDisposable link) => link switch
    {
        AncsLink a => a.IsClosed,
        HandsFreeLink h => h.IsClosed,
        MapLink m => m.IsClosed,
        _ => true,
    };

    /// The open phone, or a new one. The app hears about it once a link is up.
    private BluetoothPhone Current()
    {
        lock (gate)
        {
            if (phone is { IsOpen: true } open) return open;

            var created = phone = new BluetoothPhone(key, name);
            announced = false;
            created.OnUnpaired = () => OnUnpaired?.Invoke();
            created.OnClosed = () =>
            {
                bool current;
                lock (gate) current = phone == created;
                if (current) Dispose();
            };

            return created;
        }
    }

    /// Tells the app about the phone the first time one of its links is up.
    private void Announce()
    {
        BluetoothPhone? opened = null;
        lock (gate)
        {
            if (phone is not null && !announced)
            {
                announced = true;
                opened = phone;
            }
        }

        if (opened is not null) OnOpened?.Invoke(opened);
    }

    /// A link dropped: forget it if it is still the current one.
    private void Dropped(IDisposable? link)
    {
        lock (gate)
        {
            if (link is null) return;

            if (ReferenceEquals(notifications, link)) notifications = null;
            if (ReferenceEquals(calls, link)) calls = null;
            if (ReferenceEquals(texts, link)) texts = null;
        }

        CloseIfIdle();
    }

    /// Closes the phone once nothing links it any more, so its card goes away.
    private void CloseIfIdle()
    {
        BluetoothPhone? idle = null;
        lock (gate)
        {
            if (opening == 0 && notifications is null && calls is null && texts is null && phone is not null)
            {
                idle = phone;
                phone = null;
            }
        }

        idle?.Close("iPhone out of Bluetooth range");
    }
}
