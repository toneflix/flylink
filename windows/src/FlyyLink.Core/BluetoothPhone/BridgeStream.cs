using System.Threading.Channels;

namespace FlyyLink.Core;

/// The app's end of an in-process link: packets the app writes go to `onPacket`, and `Push` queues packets for the app to read.
internal sealed class BridgeStream(Action<NetworkPacket> onPacket, Action onClosed) : Stream
{
    private readonly Channel<byte[]> inbox = Channel.CreateUnbounded<byte[]>(new UnboundedChannelOptions { SingleReader = true });
    private readonly MemoryStream written = new();
    private readonly object gate = new();
    private ReadOnlyMemory<byte> leftover;
    private int closed;

    public override bool CanRead => true;

    public override bool CanWrite => true;

    public override bool CanSeek => false;

    public override long Length => throw new NotSupportedException();

    public override long Position
    {
        get => throw new NotSupportedException();
        set => throw new NotSupportedException();
    }

    public void Push(NetworkPacket packet) => inbox.Writer.TryWrite(packet.Serialize());

    public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
    {
        if (leftover.IsEmpty)
        {
            if (!await inbox.Reader.WaitToReadAsync(cancellationToken).ConfigureAwait(false) || !inbox.Reader.TryRead(out var next)) return 0;

            leftover = next;
        }

        var count = Math.Min(buffer.Length, leftover.Length);
        leftover[..count].CopyTo(buffer);
        leftover = leftover[count..];

        return count;
    }

    public override int Read(byte[] buffer, int offset, int count) => ReadAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();

    public override void Write(byte[] buffer, int offset, int count) => Write(buffer.AsSpan(offset, count));

    public override void Write(ReadOnlySpan<byte> buffer)
    {
        List<NetworkPacket> packets = [];
        lock (gate)
        {
            foreach (var b in buffer)
            {
                if (b != (byte)'\n')
                {
                    written.WriteByte(b);
                    continue;
                }

                if (written.Length > 0)
                {
                    try
                    {
                        packets.Add(NetworkPacket.Parse(written.ToArray()));
                    }
                    catch (ProtocolException)
                    {
                    }
                }

                written.SetLength(0);
            }
        }

        foreach (var packet in packets) onPacket(packet);
    }

    public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
    {
        Write(buffer.Span);

        return ValueTask.CompletedTask;
    }

    public override void Flush()
    {
    }

    public override Task FlushAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();

    public override void SetLength(long value) => throw new NotSupportedException();

    protected override void Dispose(bool disposing)
    {
        if (Interlocked.Exchange(ref closed, 1) == 0)
        {
            inbox.Writer.TryComplete();
            onClosed();
        }

        base.Dispose(disposing);
    }
}
