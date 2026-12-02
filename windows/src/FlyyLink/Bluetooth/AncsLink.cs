using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using FlyyLink.Core;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Devices.Enumeration;
using Windows.Foundation;

namespace FlyyLink.Bluetooth;

/// The Bluetooth LE side of an iPhone: its notifications (ANCS) and battery level.
internal sealed class AncsLink : IDisposable
{
    private readonly BluetoothLEDevice device;
    private readonly BluetoothPhone phone;
    private readonly AncsNotifications notifications;
    private readonly BluetoothBattery battery;
    private readonly List<GattDeviceService> services = [];
    private readonly List<(GattCharacteristic Characteristic, TypedEventHandler<GattCharacteristic, GattValueChangedEventArgs> Handler)> watched = [];
    private readonly Action onClosed;
    private GattSession? session;
    private int closed;

    private AncsLink(BluetoothLEDevice device, BluetoothPhone phone, Action onClosed)
    {
        this.device = device;
        this.phone = phone;
        this.onClosed = onClosed;
        notifications = new AncsNotifications(phone, WriteControlPointAsync);
        battery = new BluetoothBattery(phone);
    }

    public AncsNotifications Notifications => notifications;

    public bool IsClosed => Volatile.Read(ref closed) == 1;

    private GattCharacteristic? ControlPoint { get; set; }

    /// True for an iPhone: a device that offers ANCS.
    public static async Task<bool> OffersAncsAsync(BluetoothLEDevice device)
    {
        try
        {
            var found = await device.GetGattServicesForUuidAsync(Ancs.Service, BluetoothCacheMode.Uncached);
            foreach (var service in found.Services) service.Dispose();

            return found.Status == GattCommunicationStatus.Success && found.Services.Count > 0;
        }
        catch (Exception e) when (e is COMException or ObjectDisposedException)
        {
            return false;
        }
    }

    /// Reaches the phone's notifications, pairing first when the phone asks for it. Returns null when it can't.
    /// `onClosed` is called on a background thread when an opened link drops: out of range, or Bluetooth off.
    public static async Task<AncsLink?> OpenAsync(BluetoothLEDevice device, BluetoothPhone phone, Action<AncsNotifications> configure, Action onClosed)
    {
        var opened = false;
        var link = new AncsLink(device, phone, () =>
        {
            if (Volatile.Read(ref opened)) onClosed();
        });
        configure(link.notifications);

        try
        {
            if (!await link.ConnectAsync())
            {
                link.Dispose();
                return null;
            }
        }
        catch (Exception e) when (e is COMException or ObjectDisposedException or UnauthorizedAccessException)
        {
            System.Diagnostics.Debug.WriteLine($"Could not reach the iPhone's notifications: {e.Message}");
            link.Dispose();
            return null;
        }

        Volatile.Write(ref opened, true);
        device.ConnectionStatusChanged += link.ConnectionChanged;
        if (device.ConnectionStatus == BluetoothConnectionStatus.Disconnected) link.Dispose();

        return link.IsClosed ? null : link;
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref closed, 1) == 1) return;

        device.ConnectionStatusChanged -= ConnectionChanged;
        foreach (var (characteristic, handler) in watched) characteristic.ValueChanged -= handler;
        watched.Clear();
        phone.Remove(notifications);
        phone.Remove(battery);
        notifications.Stop();
        foreach (var service in services) service.Dispose();
        services.Clear();
        session?.Dispose();
        device.Dispose();
        onClosed();
    }

    private async Task<bool> ConnectAsync()
    {
        session = await GattSession.FromDeviceIdAsync(device.BluetoothDeviceId);
        if (session is not null) session.MaintainConnection = true;

        if (await ServiceAsync(Ancs.Service) is not GattDeviceService service) return false;

        var source = await CharacteristicAsync(service, Ancs.NotificationSource);
        ControlPoint = await CharacteristicAsync(service, Ancs.ControlPoint);
        var data = await CharacteristicAsync(service, Ancs.DataSource);
        if (source is null || ControlPoint is null || data is null) return false;

        // Apple asks for the Data Source first, so no answer is missed.
        if (!await WatchAsync(data, value => notifications.OnDataSource(value)) || !await WatchAsync(source, value => notifications.OnNotificationSource(value))) return false;

        phone.Add(notifications);
        phone.Add(battery);
        await WatchBatteryAsync();

        return true;
    }

    private async Task<bool> WriteControlPointAsync(byte[] command)
    {
        if (ControlPoint is not GattCharacteristic control || IsClosed) return false;

        var result = await control.WriteValueWithResultAsync(command.AsBuffer(), GattWriteOption.WriteWithResponse);

        return result.Status == GattCommunicationStatus.Success;
    }

    private async Task<GattDeviceService?> ServiceAsync(Guid id)
    {
        var found = await device.GetGattServicesForUuidAsync(id, BluetoothCacheMode.Uncached);
        if (found.Status != GattCommunicationStatus.Success || found.Services.Count == 0) return null;

        services.AddRange(found.Services);

        return found.Services[0];
    }

    private static async Task<GattCharacteristic?> CharacteristicAsync(GattDeviceService service, Guid id)
    {
        var found = await service.GetCharacteristicsForUuidAsync(id, BluetoothCacheMode.Uncached);

        return found.Status == GattCommunicationStatus.Success ? found.Characteristics.FirstOrDefault() : null;
    }

    /// Turns on notifications for a characteristic and passes each value on. ANCS needs an encrypted link,
    /// so an unpaired phone is paired first.
    private async Task<bool> WatchAsync(GattCharacteristic characteristic, Action<byte[]> onValue)
    {
        TypedEventHandler<GattCharacteristic, GattValueChangedEventArgs> handler = (_, args) => onValue(args.CharacteristicValue.ToArray());
        characteristic.ValueChanged += handler;
        watched.Add((characteristic, handler));

        var result = await characteristic.WriteClientCharacteristicConfigurationDescriptorWithResultAsync(GattClientCharacteristicConfigurationDescriptorValue.Notify);
        if (result.Status != GattCommunicationStatus.Success && await PairAsync())
        {
            result = await characteristic.WriteClientCharacteristicConfigurationDescriptorWithResultAsync(GattClientCharacteristicConfigurationDescriptorValue.Notify);
        }

        return result.Status == GattCommunicationStatus.Success;
    }

    /// The phone shows the code and asks to pair; this side accepts.
    private async Task<bool> PairAsync()
    {
        var pairing = device.DeviceInformation.Pairing;
        if (pairing.IsPaired) return false;

        pairing.Custom.PairingRequested += Accept;
        try
        {
            var result = await pairing.Custom.PairAsync(DevicePairingKinds.ConfirmOnly | DevicePairingKinds.ConfirmPinMatch | DevicePairingKinds.DisplayPin, DevicePairingProtectionLevel.Encryption);

            return result.Status is DevicePairingResultStatus.Paired or DevicePairingResultStatus.AlreadyPaired;
        }
        finally
        {
            pairing.Custom.PairingRequested -= Accept;
        }

        static void Accept(DeviceInformationCustomPairing sender, DevicePairingRequestedEventArgs args) => args.Accept();
    }

    private async Task WatchBatteryAsync()
    {
        if (await ServiceAsync(GattServiceUuids.Battery) is not GattDeviceService service) return;
        if (await CharacteristicAsync(service, GattCharacteristicUuids.BatteryLevel) is not GattCharacteristic level) return;

        var read = await level.ReadValueAsync(BluetoothCacheMode.Uncached);
        if (read.Status == GattCommunicationStatus.Success) Report(read.Value.ToArray());

        await WatchAsync(level, Report);
    }

    private void Report(byte[] value)
    {
        if (value.Length > 0) battery.Report(value[0]);
    }

    private void ConnectionChanged(BluetoothLEDevice sender, object args)
    {
        if (sender.ConnectionStatus == BluetoothConnectionStatus.Disconnected) Dispose();
    }
}
