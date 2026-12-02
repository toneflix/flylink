using System.Runtime.InteropServices;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Rfcomm;
using Windows.Networking.Sockets;

namespace FlyyLink.Bluetooth;

/// An open RFCOMM connection to one of a phone's classic Bluetooth services.
internal sealed class RfcommLink : IDisposable
{
    private readonly StreamSocket socket;
    private int closed;

    private RfcommLink(StreamSocket socket)
    {
        this.socket = socket;
        Input = socket.InputStream.AsStreamForRead(0);
        Output = socket.OutputStream.AsStreamForWrite(0);
    }

    public Stream Input { get; }

    public Stream Output { get; }

    /// Both directions as one stream, for protocols that take one.
    public Stream Duplex => new DuplexStream(this);

    /// Connects to the phone's service with this short id. Returns null when the phone doesn't offer it or refuses.
    public static async Task<RfcommLink?> ConnectAsync(BluetoothDevice device, ushort service)
    {
        try
        {
            var found = await device.GetRfcommServicesForIdAsync(RfcommServiceId.FromShortId(service), BluetoothCacheMode.Uncached);
            if (found.Error != BluetoothError.Success || found.Services.Count == 0) return null;

            var socket = new StreamSocket();
            var target = found.Services[0];
            await socket.ConnectAsync(target.ConnectionHostName, target.ConnectionServiceName, SocketProtectionLevel.BluetoothEncryptionAllowNullAuthentication);

            return new RfcommLink(socket);
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException or ObjectDisposedException)
        {
            System.Diagnostics.Debug.WriteLine($"Could not open Bluetooth service {service:X4}: {e.Message}");
            return null;
        }
    }

    /// Wraps a connection the phone opened to us.
    public static RfcommLink Accepted(StreamSocket socket) => new(socket);

    public void Dispose()
    {
        if (Interlocked.Exchange(ref closed, 1) == 1) return;

        Input.Dispose();
        Output.Dispose();
        socket.Dispose();
    }

    private sealed class DuplexStream(RfcommLink link) : Stream
    {
        public override bool CanRead => true;

        public override bool CanWrite => true;

        public override bool CanSeek => false;

        public override long Length => throw new NotSupportedException();

        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public override int Read(byte[] buffer, int offset, int count) => link.Input.Read(buffer, offset, count);

        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) => link.Input.ReadAsync(buffer, cancellationToken);

        public override void Write(byte[] buffer, int offset, int count) => link.Output.Write(buffer, offset, count);

        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default) => link.Output.WriteAsync(buffer, cancellationToken);

        public override void Flush() => link.Output.Flush();

        public override Task FlushAsync(CancellationToken cancellationToken) => link.Output.FlushAsync(cancellationToken);

        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();

        public override void SetLength(long value) => throw new NotSupportedException();

        protected override void Dispose(bool disposing)
        {
            if (disposing) link.Dispose();

            base.Dispose(disposing);
        }
    }
}
