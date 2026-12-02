using System.Buffers.Binary;
using System.Text;

namespace FlyyLink.Core;

/// One OBEX header. The top two bits of the id give its form: text, bytes, one byte or four bytes.
public sealed record ObexHeader(byte Id, byte[] Value)
{
    public const byte Name = 0x01;
    public const byte Type = 0x42;
    public const byte Target = 0x46;
    public const byte Body = 0x48;
    public const byte EndOfBody = 0x49;
    public const byte Who = 0x4A;
    public const byte AppParameters = 0x4C;
    public const byte ConnectionId = 0xCB;

    /// Text headers are UTF-16BE with a closing null; an empty name is sent with no bytes at all.
    public static ObexHeader Text(byte id, string text) =>
        new(id, text.Length == 0 ? [] : Encoding.BigEndianUnicode.GetBytes(text + "\0"));

    /// Type headers are ASCII with a closing null.
    public static ObexHeader Ascii(byte id, string text) => new(id, Encoding.ASCII.GetBytes(text + "\0"));

    public static ObexHeader Number(byte id, uint value)
    {
        var bytes = new byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(bytes, value);

        return new ObexHeader(id, bytes);
    }

    public string AsText() => Encoding.BigEndianUnicode.GetString(Value).TrimEnd('\0');

    public string AsAscii() => Encoding.ASCII.GetString(Value).TrimEnd('\0');

    public uint AsNumber() => Value.Length == 4 ? BinaryPrimitives.ReadUInt32BigEndian(Value) : 0;

    private int Form => Id >> 6;

    internal void WriteTo(List<byte> output)
    {
        output.Add(Id);
        switch (Form)
        {
            case 0 or 1:
                output.AddRange(BigEndian((ushort)(Value.Length + 3)));
                output.AddRange(Value);
                break;
            case 2:
                output.Add(Value.Length > 0 ? Value[0] : (byte)0);
                break;
            default:
                output.AddRange(Value.Length == 4 ? Value : new byte[4]);
                break;
        }
    }

    /// Reads one header at `offset` and returns it with the offset after it.
    internal static (ObexHeader Header, int Next) Read(ReadOnlySpan<byte> data, int offset)
    {
        var id = data[offset];
        switch (id >> 6)
        {
            case 0 or 1:
                if (data.Length < offset + 3) throw new ProtocolException("OBEX header cut short");

                var length = BinaryPrimitives.ReadUInt16BigEndian(data[(offset + 1)..]);
                if (length < 3 || data.Length < offset + length) throw new ProtocolException("OBEX header cut short");

                return (new ObexHeader(id, data.Slice(offset + 3, length - 3).ToArray()), offset + length);
            case 2:
                if (data.Length < offset + 2) throw new ProtocolException("OBEX header cut short");

                return (new ObexHeader(id, [data[offset + 1]]), offset + 2);
            default:
                if (data.Length < offset + 5) throw new ProtocolException("OBEX header cut short");

                return (new ObexHeader(id, data.Slice(offset + 1, 4).ToArray()), offset + 5);
        }
    }

    internal static byte[] BigEndian(ushort value)
    {
        var bytes = new byte[2];
        BinaryPrimitives.WriteUInt16BigEndian(bytes, value);

        return bytes;
    }
}

/// One OBEX request or response. Connect requests and their responses also carry `Fields`: version, flags and the
/// largest packet the sender takes. Set path requests carry two bytes of flags there.
public sealed record ObexPacket(byte Code, IReadOnlyList<ObexHeader> Headers, byte[]? Fields = null)
{
    public const byte Connect = 0x80;
    public const byte Disconnect = 0x81;
    public const byte Put = 0x02;
    public const byte PutFinal = 0x82;
    public const byte GetFinal = 0x83;
    public const byte SetPath = 0x85;

    public const byte Continue = 0x90;
    public const byte Success = 0xA0;
    public const byte BadRequest = 0xC0;
    public const byte NotImplemented = 0xD1;

    /// The largest packet we take.
    public const ushort MaxPacket = 0x2000;

    public bool IsSuccess => Code == Success;

    public bool IsContinue => Code == Continue;

    public ObexHeader? Header(byte id) => Headers.FirstOrDefault(h => h.Id == id);

    /// The body and end-of-body pieces, joined.
    public byte[] Body => Headers.Where(h => h.Id is ObexHeader.Body or ObexHeader.EndOfBody).SelectMany(h => h.Value).ToArray();

    public bool HasEndOfBody => Header(ObexHeader.EndOfBody) is not null;

    /// Version 1.0, no flags, and our largest packet.
    public static byte[] ConnectFields() => [0x10, 0x00, .. ObexHeader.BigEndian(MaxPacket)];

    /// The largest packet the other side takes, from connect fields.
    public ushort PeerMaxPacket => Fields is { Length: >= 4 } fields ? BinaryPrimitives.ReadUInt16BigEndian(fields.AsSpan(2)) : (ushort)255;

    public byte[] Encode()
    {
        var output = new List<byte> { Code, 0, 0 };
        if (Fields is not null) output.AddRange(Fields);
        foreach (var header in Headers) header.WriteTo(output);

        var bytes = output.ToArray();
        BinaryPrimitives.WriteUInt16BigEndian(bytes.AsSpan(1), (ushort)bytes.Length);

        return bytes;
    }

    /// Reads a packet whose first `fieldCount` bytes after the length are fields rather than headers.
    public static ObexPacket Decode(ReadOnlySpan<byte> data, int fieldCount)
    {
        if (data.Length < 3 + fieldCount) throw new ProtocolException("OBEX packet cut short");

        var fields = fieldCount > 0 ? data.Slice(3, fieldCount).ToArray() : null;
        var headers = new List<ObexHeader>();
        var offset = 3 + fieldCount;
        while (offset < data.Length)
        {
            var (header, next) = ObexHeader.Read(data, offset);
            headers.Add(header);
            offset = next;
        }

        return new ObexPacket(data[0], headers, fields);
    }
}

/// Reads and writes OBEX packets on a stream, such as a Bluetooth RFCOMM socket.
public sealed class ObexConnection(Stream stream) : IDisposable
{
    /// How long the other side has to answer a request before the connection counts as dead.
    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(15);

    private readonly SemaphoreSlim turn = new(1, 1);

    /// Sends a request and reads its response. One exchange runs at a time.
    public async Task<ObexPacket> RequestAsync(ObexPacket request, CancellationToken cancellation = default)
    {
        await turn.WaitAsync(cancellation).ConfigureAwait(false);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        timeout.CancelAfter(RequestTimeout);
        try
        {
            await WriteAsync(request, timeout.Token).ConfigureAwait(false);

            return await ReadAsync(request.Code == ObexPacket.Connect ? 4 : 0, timeout.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!cancellation.IsCancellationRequested)
        {
            stream.Dispose();
            throw new IOException("the phone stopped answering");
        }
        finally
        {
            turn.Release();
        }
    }

    /// Reads a request from the other side, as a server does.
    public Task<ObexPacket> ReadRequestAsync(CancellationToken cancellation = default) => ReadAsync(null, cancellation);

    public async Task WriteAsync(ObexPacket packet, CancellationToken cancellation = default)
    {
        await stream.WriteAsync(packet.Encode(), cancellation).ConfigureAwait(false);
        await stream.FlushAsync(cancellation).ConfigureAwait(false);
    }

    public void Dispose()
    {
        stream.Dispose();
        turn.Dispose();
    }

    /// With no `fieldCount`, it follows from the request code: connect has four bytes of fields, set path two.
    private async Task<ObexPacket> ReadAsync(int? fieldCount, CancellationToken cancellation)
    {
        var head = new byte[3];
        await stream.ReadExactlyAsync(head, cancellation).ConfigureAwait(false);

        var length = BinaryPrimitives.ReadUInt16BigEndian(head.AsSpan(1));
        if (length < 3) throw new ProtocolException("OBEX packet too short");

        var packet = new byte[length];
        head.CopyTo(packet, 0);
        await stream.ReadExactlyAsync(packet.AsMemory(3), cancellation).ConfigureAwait(false);

        var fields = fieldCount ?? head[0] switch
        {
            ObexPacket.Connect => 4,
            ObexPacket.SetPath => 2,
            _ => 0,
        };

        return ObexPacket.Decode(packet, fields);
    }
}
