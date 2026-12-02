using System.Runtime.InteropServices;
using FlyyLink.Core;
using Windows.Devices.Bluetooth;

namespace FlyyLink.Bluetooth;

/// The phone's texts over the Message Access Profile: our connection to its message server, with new text reports
/// coming through the shared notification server.
internal sealed class MapLink : IDisposable
{
    /// How often to look for new texts while the phone reports them itself.
    private static readonly TimeSpan BackupCheck = TimeSpan.FromMinutes(10);

    private readonly RfcommLink connection;
    private readonly BluetoothPhone phone;
    private readonly MapNotificationListener listener;
    private readonly ulong address;
    private readonly CancellationTokenSource stop = new();
    private readonly Action onClosed;
    private DateTimeOffset checkedAt = DateTimeOffset.Now;
    private Action<MapEvent>? onEvent;
    private int checking;
    private int closed;

    private MapLink(RfcommLink connection, BluetoothPhone phone, TextArchive archive, MapNotificationListener listener, ulong address, Action onClosed)
    {
        this.connection = connection;
        this.phone = phone;
        this.listener = listener;
        this.address = address;
        this.onClosed = onClosed;
        Texts = new MapTexts(phone, new MapClient(new ObexConnection(connection.Duplex)), archive);
    }

    public MapTexts Texts { get; }

    public bool IsClosed => Volatile.Read(ref closed) == 1;

    /// Connects and picks up recent texts. `onClosed` is called on a background thread when an opened link drops.
    public static async Task<MapLink?> OpenAsync(BluetoothDevice device, BluetoothPhone phone, TextArchive archive, MapNotificationListener listener, Action onClosed)
    {
        if (await RfcommLink.ConnectAsync(device, Map.AccessService) is not RfcommLink connection) return null;

        var opened = false;
        var link = new MapLink(connection, phone, archive, listener, device.BluetoothAddress, () =>
        {
            if (Volatile.Read(ref opened)) onClosed();
        });
        link.onEvent = change => _ = link.Run(() => link.Texts.OnEventAsync(change, link.stop.Token));
        listener.Register(link.address, link.onEvent);
        if (!await link.Run(() => link.Texts.StartAsync(link.stop.Token)))
        {
            link.Dispose();
            return null;
        }

        Volatile.Write(ref opened, true);
        phone.Add(link.Texts);

        return link;
    }

    /// Looks for new texts every time when the phone doesn't report them, and now and then when it does.
    /// Skipped while the last check is still running.
    public async Task CheckAsync()
    {
        if (Texts.IsNotifying && DateTimeOffset.Now - checkedAt < BackupCheck) return;
        if (Interlocked.Exchange(ref checking, 1) == 1) return;

        checkedAt = DateTimeOffset.Now;
        try
        {
            await Run(() => Texts.CheckAsync(stop.Token));
        }
        finally
        {
            Volatile.Write(ref checking, 0);
        }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref closed, 1) == 1) return;

        stop.Cancel();
        if (onEvent is not null) listener.Unregister(address, onEvent);
        phone.Remove(Texts);
        connection.Dispose();
        onClosed();
    }

    /// Runs a step against the phone; a failure that means the connection is gone closes the link.
    private async Task<bool> Run(Func<Task> step)
    {
        try
        {
            await step();

            return true;
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or EndOfStreamException or COMException)
        {
            Dispose();
            return false;
        }
        catch (Exception e) when (e is ProtocolException or OperationCanceledException)
        {
            System.Diagnostics.Debug.WriteLine($"Message link: {e.Message}");
            return false;
        }
    }
}
