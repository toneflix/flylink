using System.Security.Cryptography;
using System.Text;

namespace FlyyLink.Core;

/// One Bluetooth service of a linked iPhone, such as its notifications or calls.
public interface IBluetoothPhoneService
{
    /// Handles a packet the app sent to the phone. Returns false when the packet isn't this service's to handle right now.
    bool Handle(NetworkPacket packet);
}

/// An iPhone linked over Bluetooth rather than the FlyyLink app. It shows up as an ordinary `DeviceLink`, so the app's
/// notification, call and Messages features work with it unchanged: its services turn Bluetooth events into packets,
/// and packets the app sends into Bluetooth requests.
public sealed class BluetoothPhone
{
    public const string Host = "Bluetooth";

    private readonly BridgeStream stream;
    private readonly List<IBluetoothPhoneService> services = [];
    private readonly object gate = new();

    public BluetoothPhone(string key, string name)
    {
        Key = key;
        stream = new BridgeStream(Route, () => OnClosed?.Invoke());
        Link = new DeviceLink(Identity(IdFor(key), name), [], [], Host, isOutgoing: false, stream, stream, new LineReader(stream));
        Trust = new BondTrustStore(Id, () => OnUnpaired?.Invoke());
    }

    /// What identifies the phone on this PC, such as its Bluetooth address.
    public string Key { get; }

    public string Id => Link.Identity.DeviceId;

    public string Name => Link.Identity.DeviceName;

    public DeviceLink Link { get; }

    /// The trust store to create the phone's `Device` with.
    public ITrustStore Trust { get; }

    /// Called when the phone is unpaired in the app.
    public Action? OnUnpaired { get; set; }

    /// Called once the link closes, from either side.
    public Action? OnClosed { get; set; }

    public bool IsOpen => Link.IsOpen;

    /// The device id for a phone key: stable, and in the shape device ids must have.
    public static string IdFor(string key) => "bt_" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(key)))[..32].ToLowerInvariant();

    /// Starts reading. Call after the `Device` for `Link` has started, so no packet is missed.
    public void Start() => Link.Start();

    public void Add(IBluetoothPhoneService service)
    {
        lock (gate)
        {
            if (!services.Contains(service)) services.Add(service);
        }
    }

    public void Remove(IBluetoothPhoneService service)
    {
        lock (gate) services.Remove(service);
    }

    public bool Has<T>() where T : IBluetoothPhoneService
    {
        lock (gate) return services.OfType<T>().Any();
    }

    /// Sends a packet to the app, as if the phone had sent it.
    public void Deliver(NetworkPacket packet)
    {
        if (IsOpen) stream.Push(packet);
    }

    public void Close(string reason = "Bluetooth link closed") => Link.Close(reason);

    private void Route(NetworkPacket packet)
    {
        List<IBluetoothPhoneService> current;
        lock (gate) current = [.. services];

        foreach (var service in current)
        {
            try
            {
                if (service.Handle(packet)) return;
            }
            catch (Exception e)
            {
                System.Diagnostics.Debug.WriteLine($"Bluetooth phone could not handle {packet.Type}: {e.Message}");
            }
        }

        // A call the phone can't place right now ends at once, so the app doesn't wait on it.
        if (Call.RequestOf(packet)?.Action == Call.Action.Dial) Deliver(Call.Ended(""));
    }

    private static DeviceIdentity Identity(string id, string name) => new()
    {
        DeviceId = id,
        DeviceName = DeviceIdentity.SanitizeName(name, "iPhone"),
        DeviceType = DeviceType.Phone,
        IncomingCapabilities = new HashSet<string>
        {
            PacketType.BatteryRequest,
            PacketType.NotificationRequest,
            PacketType.NotificationAction,
            PacketType.CallRequest,
            PacketType.SmsRequest,
            PacketType.SmsRequestConversations,
            PacketType.SmsRequestConversation,
        },
        OutgoingCapabilities = new HashSet<string>
        {
            PacketType.Battery,
            PacketType.Notification,
            PacketType.Telephony,
            PacketType.SmsMessages,
        },
        Features = PhoneFeatures.Of(PhoneFeature.Notifications, PhoneFeature.Messages),
    };
}

/// Pairing for a Bluetooth phone: the Windows Bluetooth bond is the pairing, so the phone stays trusted until it is
/// unpaired here, which calls `onUnpair`.
public sealed class BondTrustStore(string deviceId, Action onUnpair) : ITrustStore
{
    private int forgotten;

    public byte[]? Certificate(string id) => id == deviceId && Volatile.Read(ref forgotten) == 0 ? [] : null;

    public void Trust(string id, byte[] certificate)
    {
    }

    public void Forget(string id)
    {
        if (id == deviceId && Interlocked.Exchange(ref forgotten, 1) == 0) onUnpair();
    }
}

/// The phone's battery, from the Bluetooth LE battery service iPhones offer.
public sealed class BluetoothBattery(BluetoothPhone phone) : IBluetoothPhoneService
{
    private readonly object gate = new();
    private BatteryStatus? last;

    /// Reports a battery level from the phone, 0 to 100.
    public void Report(int level)
    {
        var status = BatteryStatus.Of(Math.Clamp(level, 0, 100), isCharging: false);
        lock (gate) last = status;

        phone.Deliver(status.ToPacket());
    }

    public bool Handle(NetworkPacket packet)
    {
        if (packet.Type != PacketType.BatteryRequest) return false;

        BatteryStatus? status;
        lock (gate) status = last;

        if (status is not null) phone.Deliver(status.ToPacket());

        return true;
    }
}
