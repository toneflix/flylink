using System.Buffers.Binary;
using System.Text;
using FlyyLink.Core;
using static FlyyLink.Core.Tests.BluetoothTestKit;

namespace FlyyLink.Core.Tests;

/// An iPhone's texts over OBEX and the Message Access Profile.
public class MapTests
{
    [Fact]
    public void ObexPacketsRoundTrip()
    {
        var packet = new ObexPacket(ObexPacket.Connect, [new ObexHeader(ObexHeader.Target, Map.UuidBytes(Map.AccessTarget)), ObexHeader.Number(ObexHeader.ConnectionId, 7)], ObexPacket.ConnectFields());
        var bytes = packet.Encode();

        Assert.Equal(bytes.Length, BinaryPrimitives.ReadUInt16BigEndian(bytes.AsSpan(1)));
        Assert.Equal(new byte[] { 0xBB, 0x58, 0x2B, 0x40 }, Map.UuidBytes(Map.AccessTarget)[..4]);

        var decoded = ObexPacket.Decode(bytes, 4);
        Assert.Equal(7u, decoded.Header(ObexHeader.ConnectionId)?.AsNumber());
        Assert.Equal(ObexPacket.MaxPacket, decoded.PeerMaxPacket);
        Assert.Equal("inbox", ObexPacket.Decode(new ObexPacket(ObexPacket.GetFinal, [ObexHeader.Text(ObexHeader.Name, "inbox")]).Encode(), 0).Header(ObexHeader.Name)?.AsText());
        Assert.Equal(new byte[] { 0x01, 0x00, 0x03 }, new ObexPacket(ObexPacket.SetPath, [ObexHeader.Text(ObexHeader.Name, "")], [2, 0]).Encode()[5..]);
    }

    [Fact]
    public void BMessageParsesAndComposes()
    {
        const string incoming = "BEGIN:BMSG\r\nVERSION:1.0\r\nSTATUS:UNREAD\r\nTYPE:SMS_GSM\r\nFOLDER:TELECOM/MSG/INBOX\r\n"
            + "BEGIN:VCARD\r\nVERSION:2.1\r\nN:Lovelace;Ada\r\nFN:Ada Lovelace\r\nTEL:+15551234\r\nEND:VCARD\r\n"
            + "BEGIN:BENV\r\nBEGIN:VCARD\r\nVERSION:2.1\r\nTEL:+15550000\r\nEND:VCARD\r\n"
            + "BEGIN:BBODY\r\nCHARSET:UTF-8\r\nLENGTH:40\r\nBEGIN:MSG\r\nOn my way\r\nSee you\r\nEND:MSG\r\nEND:BBODY\r\nEND:BENV\r\nEND:BMSG\r\n";

        var parsed = BMessage.Parse(incoming);
        Assert.Equal("Ada Lovelace", parsed.SenderName);
        Assert.Equal("+15551234", parsed.SenderAddress);
        Assert.Equal(["+15550000"], parsed.Recipients);
        Assert.Equal("On my way\nSee you", parsed.Text);
        Assert.False(parsed.IsRead);
        Assert.True(parsed.IsIncoming);

        var composed = BMessage.Compose("+15551234", "Héllo");
        Assert.Contains("LENGTH:28\r\n", composed);
        var back = BMessage.Parse(composed);
        Assert.Equal(["+15551234"], back.Recipients);
        Assert.Equal("Héllo", back.Text);
        Assert.False(back.IsIncoming);
    }

    [Fact]
    public void ListingsAndEventsParse()
    {
        var listing = MapListing.Parse("<MAP-msg-listing version=\"1.0\"><msg handle=\"20000100001\" subject=\"Hi\" datetime=\"20251201T093000\" sender_name=\"Ada\" sender_addressing=\"+1555\" recipient_addressing=\"\" type=\"SMS_GSM\" read=\"no\"/></MAP-msg-listing>\0");

        Assert.Equal("20000100001", Assert.Single(listing).Handle);
        Assert.False(listing[0].IsRead);
        Assert.True(listing[0].Date > 0);
        Assert.Empty(MapListing.Parse("not xml"));

        var change = Assert.Single(MapEvent.Parse("<MAP-event-report version=\"1.0\"><event type=\"NewMessage\" handle=\"2A\" folder=\"TELECOM/MSG/INBOX\" msg_type=\"SMS_GSM\"/></MAP-event-report>"));
        Assert.True(change.IsNewMessage);
        Assert.Equal("2A", change.Handle);
    }

    [Fact]
    public void ArchiveGroupsByPerson()
    {
        var archive = new TextArchive();

        Assert.Equal(TextArchive.ThreadFor("+1 555-1234"), TextArchive.ThreadFor("+15551234"));
        Assert.NotEqual(TextArchive.ThreadFor("+15551234"), TextArchive.ThreadFor("15551234"));
        Assert.Equal(42, TextArchive.IdFor("2A"));

        var thread = TextArchive.ThreadFor("+15551234");
        Assert.True(archive.Add(new SmsMessage(1, thread, "one", [new SmsAddress("+15551234")], 100, true)));
        Assert.False(archive.Add(new SmsMessage(1, thread, "one", [new SmsAddress("+15551234")], 100, true)));
        archive.Add(new SmsMessage(2, thread, "two", [new SmsAddress("+15551234")], 200, false));
        archive.Add(new SmsMessage(3, TextArchive.ThreadFor("+1999"), "other", [new SmsAddress("+1999")], 150, true));

        Assert.Equal(new long[] { 2, 3 }, archive.Latest().Select(m => m.Id).Order().ToArray());
        Assert.Equal(new long[] { 2, 1 }, archive.Conversation(thread).Select(m => m.Id).ToArray());
        Assert.Equal(new long[] { 1 }, archive.Conversation(thread, before: 200).Select(m => m.Id).ToArray());
    }

    [Fact]
    public void ArchiveSurvivesRestart()
    {
        var path = Path.Combine(Path.GetTempPath(), $"texts-{Guid.NewGuid():N}.json");
        try
        {
            new TextArchive(path).Add(new SmsMessage(1, 9, "kept", [new SmsAddress("+1")], 100, true));

            Assert.Equal("kept", Assert.Single(new TextArchive(path).Latest()).Body);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public async Task MapTextsReadAndSendThroughThePhone()
    {
        var (client, server) = await Sockets();
        var (phone, packets) = Listen();
        var archive = new TextArchive();
        var texts = new MapTexts(phone, new MapClient(new ObexConnection(client)), archive);
        var fake = Task.Run(() => FakeMessageServer(new ObexConnection(server)));

        await texts.StartAsync().WaitAsync(TimeSpan.FromSeconds(10));
        Assert.True(texts.IsNotifying);

        var first = Sms.Messages(await packets.Next());
        var message = Assert.Single(first!);
        Assert.Equal("On my way", message.Body);
        Assert.Equal("Ada Lovelace", message.Addresses[0].Name);
        Assert.True(message.IsIncoming);

        Assert.True(texts.Handle(Sms.RequestConversations()));
        Assert.Single(Sms.Messages(await packets.Next())!);

        Assert.True(texts.Handle(Sms.Send(["+15551234"], "Coming")));
        var sent = Assert.Single(Sms.Messages(await packets.Next())!);
        Assert.False(sent.IsIncoming);
        Assert.Equal(message.ThreadId, sent.ThreadId);
        Assert.Equal("Ada Lovelace", sent.Addresses[0].Name);
        Assert.Equal(0x99, sent.Id);

        Assert.Equal("Coming", (await fake.WaitAsync(TimeSpan.FromSeconds(10))).Text);
    }

    [Fact]
    public async Task NotificationServerReportsNewMessages()
    {
        var (client, server) = await Sockets();
        var events = new List<MapEvent>();
        var serving = new MapNotificationServer(events.Add).ServeAsync(new ObexConnection(server));
        var phone = new ObexConnection(client);

        var connected = await phone.RequestAsync(new ObexPacket(ObexPacket.Connect, [new ObexHeader(ObexHeader.Target, Map.UuidBytes(Map.NotificationTarget))], ObexPacket.ConnectFields()));
        Assert.True(connected.IsSuccess);
        Assert.Equal(Map.UuidBytes(Map.NotificationTarget), connected.Header(ObexHeader.Who)?.Value);

        var report = Encoding.UTF8.GetBytes("<MAP-event-report version=\"1.0\"><event type=\"NewMessage\" handle=\"2A\" folder=\"TELECOM/MSG/INBOX\" msg_type=\"SMS_GSM\"/></MAP-event-report>");
        Assert.True((await phone.RequestAsync(new ObexPacket(ObexPacket.Put, [new ObexHeader(ObexHeader.Body, report[..20])]))).IsContinue);
        Assert.True((await phone.RequestAsync(new ObexPacket(ObexPacket.PutFinal, [new ObexHeader(ObexHeader.EndOfBody, report[20..])]))).IsSuccess);
        Assert.True((await phone.RequestAsync(new ObexPacket(ObexPacket.Disconnect, []))).IsSuccess);
        await serving.WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal("2A", Assert.Single(events).Handle);
    }

    /// Plays a phone's message server: one text in the inbox, nothing sent, and takes one pushed text.
    private static async Task<BMessage> FakeMessageServer(ObexConnection obex)
    {
        const string inbox = "<MAP-msg-listing version=\"1.0\"><msg handle=\"2A\" datetime=\"20251201T093000\" type=\"SMS_GSM\" read=\"no\"/></MAP-msg-listing>";
        const string message = "BEGIN:BMSG\r\nVERSION:1.0\r\nSTATUS:UNREAD\r\nTYPE:SMS_GSM\r\nFOLDER:TELECOM/MSG/INBOX\r\nBEGIN:VCARD\r\nVERSION:2.1\r\nFN:Ada Lovelace\r\nTEL:+15551234\r\nEND:VCARD\r\nBEGIN:BENV\r\nBEGIN:BBODY\r\nCHARSET:UTF-8\r\nLENGTH:30\r\nBEGIN:MSG\r\nOn my way\r\nEND:MSG\r\nEND:BBODY\r\nEND:BENV\r\nEND:BMSG\r\n";
        var pushed = new List<byte>();
        var getsOfMessage = 0;
        var markedUnread = 0;

        while (true)
        {
            var request = await obex.ReadRequestAsync();
            var type = request.Header(ObexHeader.Type)?.AsAscii();
            var name = request.Header(ObexHeader.Name)?.AsText();
            switch (request.Code)
            {
                case ObexPacket.Connect:
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Success, [ObexHeader.Number(ObexHeader.ConnectionId, 3)], [0x10, 0, 0x01, 0x00]));
                    break;
                case ObexPacket.SetPath:
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Success, []));
                    break;
                case ObexPacket.PutFinal when type == "x-bt/MAP-NotificationRegistration":
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Success, []));
                    break;
                case ObexPacket.PutFinal when type == "x-bt/messageStatus":
                    // Put back to unread after it was read.
                    Assert.Equal("2A", name);
                    markedUnread++;
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Success, []));
                    break;
                case ObexPacket.GetFinal when type == "x-bt/MAP-msg-listing":
                    var body = Encoding.UTF8.GetBytes(name == Map.Inbox ? inbox : "<MAP-msg-listing version=\"1.0\"/>");
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Success, [new ObexHeader(ObexHeader.EndOfBody, body)]));
                    break;
                case ObexPacket.GetFinal when type == "x-bt/message":
                    // Sent in two parts, as long messages are.
                    var bytes = Encoding.UTF8.GetBytes(message);
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Continue, [new ObexHeader(ObexHeader.Body, bytes[..50])]));
                    getsOfMessage++;
                    var more = await obex.ReadRequestAsync();
                    Assert.Equal(ObexPacket.GetFinal, more.Code);
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Success, [new ObexHeader(ObexHeader.EndOfBody, bytes[50..])]));
                    break;
                case ObexPacket.GetFinal:
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Success, []));
                    break;
                case ObexPacket.Put:
                    pushed.AddRange(request.Body);
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Continue, []));
                    break;
                case ObexPacket.PutFinal:
                    pushed.AddRange(request.Body);
                    await obex.WriteAsync(new ObexPacket(ObexPacket.Success, [ObexHeader.Text(ObexHeader.Name, "99")]));
                    Assert.Equal(1, getsOfMessage);
                    Assert.Equal(1, markedUnread);
                    return BMessage.Parse(Encoding.UTF8.GetString([.. pushed]));
            }
        }
    }
}
