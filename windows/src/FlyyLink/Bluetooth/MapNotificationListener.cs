using System.Globalization;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using FlyyLink.Core;
using Windows.Devices.Bluetooth.Rfcomm;
using Windows.Networking.Sockets;

namespace FlyyLink.Bluetooth;

/// Our message notification server, which phones connect to when a text arrives. One serves every phone, and each
/// connection's events go to the phone it came from.
internal sealed class MapNotificationListener : IDisposable
{
    private readonly Dictionary<ulong, Action<MapEvent>> phones = [];
    private readonly object gate = new();
    private RfcommServiceProvider? provider;
    private StreamSocketListener? listener;

    /// Offers the server's Bluetooth service.
    public async Task StartAsync()
    {
        try
        {
            provider = await RfcommServiceProvider.CreateAsync(RfcommServiceId.FromShortId(Map.NotificationService));
            listener = new StreamSocketListener();
            listener.ConnectionReceived += (sender, args) => _ = ServeAsync(args.Socket);
            await listener.BindServiceNameAsync(provider.ServiceId.AsString(), SocketProtectionLevel.BluetoothEncryptionAllowNullAuthentication);
            foreach (var (id, value) in ServiceRecord()) provider.SdpRawAttributes.Add(id, value.AsBuffer());
            provider.StartAdvertising(listener);
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException)
        {
            System.Diagnostics.Debug.WriteLine($"Could not offer the message notification server: {e.Message}");
        }
    }

    /// Sends events from the phone with this Bluetooth address to `onEvent`.
    public void Register(ulong address, Action<MapEvent> onEvent)
    {
        lock (gate) phones[address] = onEvent;
    }

    /// Stops sending this phone's events to `onEvent`, unless a newer link took its place.
    public void Unregister(ulong address, Action<MapEvent> onEvent)
    {
        lock (gate)
        {
            if (phones.TryGetValue(address, out var current) && current == onEvent) phones.Remove(address);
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

        listener?.Dispose();
    }

    /// A Bluetooth host name looks like "(a1:b2:c3:d4:e5:f6)".
    private static ulong? AddressOf(string name)
    {
        var hex = new string(name.Where(Uri.IsHexDigit).ToArray());

        return ulong.TryParse(hex, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var address) ? address : null;
    }

    private Action<MapEvent>? HandlerFor(StreamSocket socket)
    {
        var address = AddressOf(socket.Information.RemoteHostName?.RawName ?? "");
        lock (gate)
        {
            if (address is ulong known && phones.TryGetValue(known, out var handler)) return handler;

            return phones.Count == 1 ? phones.Values.First() : null;
        }
    }

    private async Task ServeAsync(StreamSocket socket)
    {
        using var accepted = RfcommLink.Accepted(socket);
        if (HandlerFor(socket) is not Action<MapEvent> handler) return;

        try
        {
            using var obex = new ObexConnection(accepted.Duplex);
            await new MapNotificationServer(handler).ServeAsync(obex);
        }
        catch (Exception e)
        {
            // The phone hung up without saying goodbye; the message server connection is unaffected.
            System.Diagnostics.Debug.WriteLine($"Message notifications ended: {e.Message}");
        }
    }

    /// The service record entries the profile asks for: name, profile version 1.2 and supported features.
    private static IEnumerable<(uint Id, byte[] Value)> ServiceRecord()
    {
        const uint ServiceName = 0x0100;
        const uint ProfileDescriptors = 0x0009;
        const uint SupportedFeatures = 0x0317;
        var name = System.Text.Encoding.UTF8.GetBytes("FlyyLink MNS");

        yield return (ServiceName, [0x25, (byte)name.Length, .. name]);
        yield return (ProfileDescriptors, [0x35, 0x08, 0x35, 0x06, 0x19, (byte)(Map.Profile >> 8), (byte)(Map.Profile & 0xFF), 0x09, 0x01, 0x02]);
        yield return (SupportedFeatures, [0x0A, 0x00, 0x00, 0x00, 0x03]);
    }
}
