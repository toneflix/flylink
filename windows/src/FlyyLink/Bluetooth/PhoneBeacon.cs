using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using System.Text.Json.Nodes;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.GenericAttributeProfile;

namespace FlyyLink.Bluetooth;

/// A Bluetooth LE service this PC offers so the FlyyLink iPhone app can find it and connect. Once the phone reads who
/// we are, its connection lets us reach its notifications.
internal sealed class PhoneBeacon(string ownId, string ownName) : IDisposable
{
    public static readonly Guid Service = new("946c5117-124b-4939-8f61-9a03639850a4");
    public static readonly Guid ComputerCharacteristic = new("946c5117-124b-4939-8f61-9a03639850a5");

    private GattServiceProvider? provider;

    /// Called on a background thread with the Bluetooth LE device id of a phone that connected.
    public Action<string>? OnPhone { get; set; }

    public async Task StartAsync()
    {
        try
        {
            var created = await GattServiceProvider.CreateAsync(Service);
            if (created.Error != BluetoothError.Success) return;

            var characteristic = await created.ServiceProvider.Service.CreateCharacteristicAsync(ComputerCharacteristic, new GattLocalCharacteristicParameters
            {
                CharacteristicProperties = GattCharacteristicProperties.Read,
                ReadProtectionLevel = GattProtectionLevel.Plain,
                UserDescription = "FlyyLink computer",
            });
            if (characteristic.Error != BluetoothError.Success) return;

            characteristic.Characteristic.ReadRequested += Read;
            provider = created.ServiceProvider;
            provider.StartAdvertising(new GattServiceProviderAdvertisingParameters { IsConnectable = true, IsDiscoverable = true });
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException)
        {
            // No Bluetooth LE adapter, or it can't advertise.
            System.Diagnostics.Debug.WriteLine($"Could not offer the iPhone service: {e.Message}");
        }
    }

    public void Dispose()
    {
        try
        {
            provider?.StopAdvertising();
        }
        catch (COMException)
        {
        }

        provider = null;
    }

    private async void Read(GattLocalCharacteristic sender, GattReadRequestedEventArgs args)
    {
        var deferral = args.GetDeferral();
        try
        {
            var request = await args.GetRequestAsync();
            if (request is null) return;

            var who = Encoding.UTF8.GetBytes(new JsonObject { ["id"] = ownId, ["name"] = ownName }.ToJsonString());
            var offset = (int)Math.Min(request.Offset, (uint)who.Length);
            request.RespondWithValue(who.AsBuffer(offset, who.Length - offset));
            OnPhone?.Invoke(args.Session.DeviceId.Id);
        }
        catch (COMException e)
        {
            System.Diagnostics.Debug.WriteLine($"iPhone read failed: {e.Message}");
        }
        finally
        {
            deferral.Complete();
        }
    }
}
