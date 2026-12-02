using System.Text;
using FlyyLink.Core;
using Windows.Devices.Bluetooth;

namespace FlyyLink.Bluetooth;

/// The phone's calls over the Hands-Free Profile, on an RFCOMM connection to its audio gateway.
internal sealed class HandsFreeLink : IDisposable
{
    /// The audio gateway's short id: the phone's side of hands-free.
    private const ushort AudioGateway = 0x111F;

    private readonly RfcommLink connection;
    private readonly BluetoothPhone phone;
    private readonly SemaphoreSlim writing = new(1, 1);
    private readonly CancellationTokenSource stop = new();
    private readonly Decoder decoder = Encoding.UTF8.GetDecoder();
    private int closed;

    private readonly Action onClosed;

    private HandsFreeLink(RfcommLink connection, BluetoothPhone phone, Action onClosed)
    {
        this.connection = connection;
        this.phone = phone;
        this.onClosed = onClosed;
        Calls = new HandsFreeCalls(phone, command => _ = WriteAsync(command));
    }

    public HandsFreeCalls Calls { get; }

    /// Connects and starts setting up. Returns null when the phone has no free hands-free connection,
    /// such as while Windows or another app holds it. `onClosed` is called on a background thread when it drops.
    public static async Task<HandsFreeLink?> OpenAsync(BluetoothDevice device, BluetoothPhone phone, Action<HandsFreeCalls> configure, Action onClosed)
    {
        if (await RfcommLink.ConnectAsync(device, AudioGateway) is not RfcommLink connection) return null;

        var link = new HandsFreeLink(connection, phone, onClosed);
        configure(link.Calls);
        link.Calls.OnStuck = link.Dispose;
        phone.Add(link.Calls);
        _ = Task.Run(link.ReadAsync);
        link.Calls.Start();

        return link;
    }

    public bool IsClosed => Volatile.Read(ref closed) == 1;

    public void Dispose()
    {
        if (Interlocked.Exchange(ref closed, 1) == 1) return;

        stop.Cancel();
        phone.Remove(Calls);
        connection.Dispose();
        onClosed();
    }

    private async Task ReadAsync()
    {
        var buffer = new byte[1024];
        var chars = new char[Encoding.UTF8.GetMaxCharCount(buffer.Length)];
        try
        {
            while (!stop.IsCancellationRequested)
            {
                var read = await connection.Input.ReadAsync(buffer, stop.Token);
                if (read == 0) break;

                var count = decoder.GetChars(buffer, 0, read, chars, 0);
                Calls.Receive(new string(chars, 0, count));
            }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or OperationCanceledException or System.Runtime.InteropServices.COMException)
        {
        }

        Dispose();
    }

    private async Task WriteAsync(string command)
    {
        await writing.WaitAsync();
        try
        {
            await connection.Output.WriteAsync(Encoding.ASCII.GetBytes(command), stop.Token);
            await connection.Output.FlushAsync(stop.Token);
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or OperationCanceledException or System.Runtime.InteropServices.COMException)
        {
            Dispose();
        }
        finally
        {
            writing.Release();
        }
    }
}
