using System.Globalization;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace FlyyLink.Core;

/// The Bluetooth Message Access Profile: the phone's message server (MAS), which we read and send texts through,
/// and our notification server (MNS), which the phone tells about new texts.
public static class Map
{
    /// RFCOMM short ids of the two services.
    public const ushort AccessService = 0x1132;
    public const ushort NotificationService = 0x1133;

    /// The profile's id, for our notification server's service record.
    public const ushort Profile = 0x1134;

    public static readonly Guid AccessTarget = new("bb582b40-420c-11db-b0de-0800200c9a66");
    public static readonly Guid NotificationTarget = new("bb582b41-420c-11db-b0de-0800200c9a66");

    public const string Inbox = "inbox";
    public const string Sent = "sent";
    public const string Outbox = "outbox";

    internal const byte MaxListCount = 0x01;
    internal const byte Attachment = 0x0A;
    internal const byte NotificationStatus = 0x0E;
    internal const byte Charset = 0x14;
    internal const byte StatusIndicator = 0x17;
    internal const byte StatusValue = 0x18;
    internal const byte Utf8 = 0x01;

    /// The OBEX bytes of a target UUID: big-endian, as written.
    public static byte[] UuidBytes(Guid uuid) => Convert.FromHexString(uuid.ToString("N"));

    /// Application parameters: a tag, a length and the value, one after another.
    internal static byte[] Parameters(params (byte Tag, byte[] Value)[] parameters) =>
        parameters.SelectMany(p => new[] { p.Tag, (byte)p.Value.Length }.Concat(p.Value)).ToArray();

    /// "20251201T093000" or with a zone such as "+0100", as Unix milliseconds.
    internal static long ParseTime(string? value)
    {
        if (value is null) return 0;

        string[] formats = ["yyyyMMdd'T'HHmmsszzz", "yyyyMMdd'T'HHmmss"];
        var withZone = value.Length > 15 ? value.Insert(value.Length - 2, ":") : value;

        return DateTimeOffset.TryParseExact(withZone, formats, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var time)
            ? time.ToUnixTimeMilliseconds()
            : 0;
    }
}

/// One message in a folder listing.
public sealed record MapListing(string Handle, string Subject, long Date, string SenderName, string SenderAddress, string RecipientAddress, bool IsRead)
{
    public static IReadOnlyList<MapListing> Parse(string xml) => MapXml.Elements(xml, "msg")
        .Where(m => m.Attribute("handle") is not null)
        .Select(m => new MapListing(
            (string)m.Attribute("handle")!,
            (string?)m.Attribute("subject") ?? "",
            Map.ParseTime((string?)m.Attribute("datetime")),
            (string?)m.Attribute("sender_name") ?? "",
            (string?)m.Attribute("sender_addressing") ?? "",
            (string?)m.Attribute("recipient_addressing") ?? "",
            (string?)m.Attribute("read") == "yes"))
        .ToList();
}

/// A change the phone reported to our notification server, such as a new message.
public sealed record MapEvent(string Type, string Handle, string Folder)
{
    public const string NewMessage = "NewMessage";

    public bool IsNewMessage => Type == NewMessage;

    public static IReadOnlyList<MapEvent> Parse(string xml) => MapXml.Elements(xml, "event")
        .Select(e => new MapEvent((string?)e.Attribute("type") ?? "", (string?)e.Attribute("handle") ?? "", (string?)e.Attribute("folder") ?? ""))
        .Where(e => e.Handle.Length > 0)
        .ToList();
}

/// A message in the profile's bMessage format: a vCard for the sender, vCards for recipients, then the text.
public sealed record BMessage(string Folder, bool IsRead, string SenderName, string SenderAddress, IReadOnlyList<string> Recipients, string Text)
{
    public bool IsIncoming => !Folder.Contains("sent", StringComparison.OrdinalIgnoreCase) && !Folder.Contains("outbox", StringComparison.OrdinalIgnoreCase);

    public static BMessage Parse(string text)
    {
        var lines = text.Replace("\r\n", "\n").Split('\n');
        var folder = "";
        var read = true;
        string? senderName = null;
        string? senderAddress = null;
        var recipients = new List<string>();
        var body = new StringBuilder();
        var depth = 0;
        var inEnvelope = false;
        var inMessage = false;

        foreach (var line in lines)
        {
            if (inMessage)
            {
                if (line == "END:MSG")
                {
                    inMessage = false;
                    continue;
                }

                if (body.Length > 0) body.Append('\n');
                body.Append(line);
                continue;
            }

            switch (line)
            {
                case "BEGIN:MSG":
                    inMessage = true;
                    continue;
                case "BEGIN:BENV":
                    inEnvelope = true;
                    continue;
                case "BEGIN:VCARD":
                    depth++;
                    continue;
                case "END:VCARD":
                    depth--;
                    continue;
            }

            var colon = line.IndexOf(':');
            if (colon < 0) continue;

            var key = line[..colon].Split(';')[0];
            var value = line[(colon + 1)..].Trim();
            switch (key)
            {
                case "STATUS":
                    read = value != "UNREAD";
                    break;
                case "FOLDER":
                    folder = value;
                    break;
                case "FN" when depth > 0 && !inEnvelope:
                    senderName = value;
                    break;
                case "TEL" when depth > 0 && !inEnvelope:
                    senderAddress = value;
                    break;
                case "TEL" when depth > 0 && inEnvelope && value.Length > 0:
                    recipients.Add(value);
                    break;
            }
        }

        return new BMessage(folder, read, senderName ?? "", senderAddress ?? "", recipients, body.ToString());
    }

    /// A text to send to `address`, for the phone's outbox.
    public static string Compose(string address, string text)
    {
        var message = $"BEGIN:MSG\r\n{text.Replace("\r\n", "\n").Replace("\n", "\r\n")}\r\nEND:MSG\r\n";
        var builder = new StringBuilder();
        builder.Append("BEGIN:BMSG\r\nVERSION:1.0\r\nSTATUS:READ\r\nTYPE:SMS_GSM\r\nFOLDER:telecom/msg/outbox\r\n");
        builder.Append("BEGIN:VCARD\r\nVERSION:2.1\r\nN:\r\nTEL:\r\nEND:VCARD\r\n");
        builder.Append("BEGIN:BENV\r\n");
        builder.Append($"BEGIN:VCARD\r\nVERSION:2.1\r\nN:\r\nTEL:{address}\r\nEND:VCARD\r\n");
        builder.Append($"BEGIN:BBODY\r\nCHARSET:UTF-8\r\nLENGTH:{Encoding.UTF8.GetByteCount(message)}\r\n");
        builder.Append(message);
        builder.Append("END:BBODY\r\nEND:BENV\r\nEND:BMSG\r\n");

        return builder.ToString();
    }
}

/// Reads and sends messages through the phone's message server, once connected.
public sealed class MapClient(ObexConnection obex)
{
    private uint connection;
    private int maxPacket = 255;

    public async Task ConnectAsync(CancellationToken cancellation = default)
    {
        var response = await obex.RequestAsync(
            new ObexPacket(ObexPacket.Connect, [new ObexHeader(ObexHeader.Target, Map.UuidBytes(Map.AccessTarget))], ObexPacket.ConnectFields()),
            cancellation).ConfigureAwait(false);

        if (!response.IsSuccess) throw new ProtocolException($"message server refused to connect ({response.Code:X2})");

        connection = response.Header(ObexHeader.ConnectionId)?.AsNumber() ?? 0;
        maxPacket = Math.Min(response.PeerMaxPacket, ObexPacket.MaxPacket);
    }

    /// Asks the phone to tell our notification server about new messages.
    public async Task<bool> NotifyAsync(bool on, CancellationToken cancellation = default)
    {
        var response = await PutAsync(
            [
                ObexHeader.Ascii(ObexHeader.Type, "x-bt/MAP-NotificationRegistration"),
                new ObexHeader(ObexHeader.AppParameters, Map.Parameters((Map.NotificationStatus, [on ? (byte)1 : (byte)0]))),
            ],
            [0x30],
            cancellation).ConfigureAwait(false);

        return response.IsSuccess;
    }

    /// Moves to telecom/msg, where the inbox, sent and outbox folders are.
    public async Task OpenMessagesAsync(CancellationToken cancellation = default)
    {
        await SetPathAsync("", cancellation).ConfigureAwait(false);
        await SetPathAsync("telecom", cancellation).ConfigureAwait(false);
        await SetPathAsync("msg", cancellation).ConfigureAwait(false);
    }

    public async Task<IReadOnlyList<MapListing>> ListAsync(string folder, int count, CancellationToken cancellation = default)
    {
        var body = await GetAsync(
            [
                ObexHeader.Text(ObexHeader.Name, folder),
                ObexHeader.Ascii(ObexHeader.Type, "x-bt/MAP-msg-listing"),
                new ObexHeader(ObexHeader.AppParameters, Map.Parameters((Map.MaxListCount, ObexHeader.BigEndian((ushort)count)))),
            ],
            cancellation).ConfigureAwait(false);

        return MapListing.Parse(Encoding.UTF8.GetString(body));
    }

    public async Task<BMessage> GetAsync(string handle, CancellationToken cancellation = default)
    {
        var body = await GetAsync(
            [
                ObexHeader.Text(ObexHeader.Name, handle),
                ObexHeader.Ascii(ObexHeader.Type, "x-bt/message"),
                new ObexHeader(ObexHeader.AppParameters, Map.Parameters((Map.Attachment, [0]), (Map.Charset, [Map.Utf8]))),
            ],
            cancellation).ConfigureAwait(false);

        return BMessage.Parse(Encoding.UTF8.GetString(body));
    }

    /// Marks a message unread again, since reading it through the profile can mark it read on the phone.
    public async Task<bool> MarkUnreadAsync(string handle, CancellationToken cancellation = default)
    {
        var response = await PutAsync(
            [
                ObexHeader.Text(ObexHeader.Name, handle),
                ObexHeader.Ascii(ObexHeader.Type, "x-bt/messageStatus"),
                new ObexHeader(ObexHeader.AppParameters, Map.Parameters((Map.StatusIndicator, [0]), (Map.StatusValue, [0]))),
            ],
            [0x30],
            cancellation).ConfigureAwait(false);

        return response.IsSuccess;
    }

    /// Sends a text and returns the handle the phone gave it, if any.
    public async Task<string?> SendAsync(string address, string text, CancellationToken cancellation = default)
    {
        var response = await PutAsync(
            [
                ObexHeader.Text(ObexHeader.Name, Map.Outbox),
                ObexHeader.Ascii(ObexHeader.Type, "x-bt/message"),
                new ObexHeader(ObexHeader.AppParameters, Map.Parameters((Map.Charset, [Map.Utf8]))),
            ],
            Encoding.UTF8.GetBytes(BMessage.Compose(address, text)),
            cancellation).ConfigureAwait(false);

        if (!response.IsSuccess) throw new ProtocolException($"phone did not send the text ({response.Code:X2})");

        return response.Header(ObexHeader.Name)?.AsText();
    }

    public async Task DisconnectAsync(CancellationToken cancellation = default) =>
        await obex.RequestAsync(new ObexPacket(ObexPacket.Disconnect, [ConnectionHeader]), cancellation).ConfigureAwait(false);

    private ObexHeader ConnectionHeader => ObexHeader.Number(ObexHeader.ConnectionId, connection);

    /// An empty name goes back to the root folder.
    private async Task SetPathAsync(string folder, CancellationToken cancellation)
    {
        var response = await obex.RequestAsync(
            new ObexPacket(ObexPacket.SetPath, [ConnectionHeader, ObexHeader.Text(ObexHeader.Name, folder)], [0x02, 0x00]),
            cancellation).ConfigureAwait(false);

        if (!response.IsSuccess) throw new ProtocolException($"phone has no {folder} folder ({response.Code:X2})");
    }

    /// Asks for an object and collects its body, which may come over several responses.
    private async Task<byte[]> GetAsync(IReadOnlyList<ObexHeader> headers, CancellationToken cancellation)
    {
        var body = new List<byte>();
        var request = new ObexPacket(ObexPacket.GetFinal, [ConnectionHeader, .. headers]);
        while (true)
        {
            var response = await obex.RequestAsync(request, cancellation).ConfigureAwait(false);
            body.AddRange(response.Body);
            if (response.IsSuccess) return [.. body];
            if (!response.IsContinue) throw new ProtocolException($"phone refused the request ({response.Code:X2})");

            request = new ObexPacket(ObexPacket.GetFinal, [ConnectionHeader]);
        }
    }

    /// Sends an object, split into pieces that fit the phone's largest packet.
    private async Task<ObexPacket> PutAsync(IReadOnlyList<ObexHeader> headers, byte[] body, CancellationToken cancellation)
    {
        var first = new List<ObexHeader> { ConnectionHeader };
        first.AddRange(headers);

        // Room for the packet's own three bytes, the body header's three, and the headers sent with the first piece.
        var headerBytes = new ObexPacket(ObexPacket.Put, first).Encode().Length;
        var offset = 0;
        while (true)
        {
            var isFirst = offset == 0;
            var room = Math.Max(1, maxPacket - 3 - (isFirst ? headerBytes : 8));
            var piece = body.AsSpan(offset, Math.Min(room, body.Length - offset)).ToArray();
            offset += piece.Length;
            var last = offset >= body.Length;
            var pieceHeaders = isFirst ? first : [ConnectionHeader];
            var packet = new ObexPacket(
                last ? ObexPacket.PutFinal : ObexPacket.Put,
                [.. pieceHeaders, new ObexHeader(last ? ObexHeader.EndOfBody : ObexHeader.Body, piece)]);

            var response = await obex.RequestAsync(packet, cancellation).ConfigureAwait(false);
            if (last || !response.IsContinue) return response;
        }
    }
}

/// Our notification server: the phone connects to it and reports events such as new messages.
public sealed class MapNotificationServer(Action<MapEvent> onEvent)
{
    private const uint ConnectionId = 1;

    /// Serves one connection from the phone until it disconnects or the connection drops.
    public async Task ServeAsync(ObexConnection obex, CancellationToken cancellation = default)
    {
        var body = new List<byte>();
        while (!cancellation.IsCancellationRequested)
        {
            var request = await obex.ReadRequestAsync(cancellation).ConfigureAwait(false);
            switch (request.Code)
            {
                case ObexPacket.Connect:
                    await obex.WriteAsync(new ObexPacket(
                        ObexPacket.Success,
                        [ObexHeader.Number(ObexHeader.ConnectionId, ConnectionId), new ObexHeader(ObexHeader.Who, Map.UuidBytes(Map.NotificationTarget))],
                        ObexPacket.ConnectFields()), cancellation).ConfigureAwait(false);
                    break;
                case ObexPacket.Put:
                    body.AddRange(request.Body);
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Continue, []), cancellation).ConfigureAwait(false);
                    break;
                case ObexPacket.PutFinal:
                    body.AddRange(request.Body);
                    Report(Encoding.UTF8.GetString([.. body]));
                    body.Clear();
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Success, []), cancellation).ConfigureAwait(false);
                    break;
                case ObexPacket.Disconnect:
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Success, []), cancellation).ConfigureAwait(false);
                    return;
                default:
                    await obex.WriteAsync(new ObexPacket(ObexPacket.NotImplemented, []), cancellation).ConfigureAwait(false);
                    break;
            }
        }
    }

    private void Report(string xml)
    {
        foreach (var change in MapEvent.Parse(xml)) onEvent(change);
    }
}

internal static class MapXml
{
    /// The named elements of a listing or event report, or none when it doesn't parse.
    public static IEnumerable<XElement> Elements(string xml, string name)
    {
        try
        {
            return XDocument.Parse(xml.Trim('\0', ' ', '\r', '\n')).Descendants(name).ToList();
        }
        catch (XmlException)
        {
            return [];
        }
    }
}
