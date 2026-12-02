namespace FlyyLink.Core;

/// An iPhone's texts over the Message Access Profile, answering the app's SMS packets from the `TextArchive`
/// and sending replies through the phone.
public sealed class MapTexts(BluetoothPhone phone, MapClient client, TextArchive archive) : IBluetoothPhoneService
{
    /// How many recent messages to look at in each folder when checking for new ones.
    private const int CheckCount = 30;

    private readonly SemaphoreSlim busy = new(1, 1);

    /// True when the phone agreed to report new messages, so checking now and then is only a backup.
    public bool IsNotifying { get; private set; }

    /// Connects, asks for new message reports, and picks up recent texts.
    public async Task StartAsync(CancellationToken cancellation = default)
    {
        await busy.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            await client.ConnectAsync(cancellation).ConfigureAwait(false);
            IsNotifying = await TryAsync(() => client.NotifyAsync(true, cancellation)).ConfigureAwait(false);
            await client.OpenMessagesAsync(cancellation).ConfigureAwait(false);
        }
        finally
        {
            busy.Release();
        }

        await CheckAsync(cancellation).ConfigureAwait(false);
    }

    /// Looks for messages the archive doesn't have yet in the inbox and sent folders. A folder the phone refuses is skipped.
    public async Task CheckAsync(CancellationToken cancellation = default)
    {
        List<SmsMessage> added = [];
        await busy.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            foreach (var folder in new[] { Map.Inbox, Map.Sent })
            {
                IReadOnlyList<MapListing> listing;
                try
                {
                    listing = await client.ListAsync(folder, CheckCount, cancellation).ConfigureAwait(false);
                }
                catch (ProtocolException e)
                {
                    System.Diagnostics.Debug.WriteLine($"Could not list {folder}: {e.Message}");
                    continue;
                }

                foreach (var item in listing.Where(i => !archive.Contains(TextArchive.IdFor(i.Handle))))
                {
                    if (await FetchAsync(item.Handle, folder, item.Date, item.IsRead, cancellation).ConfigureAwait(false) is SmsMessage message) added.Add(message);
                }
            }
        }
        finally
        {
            Keep(added);
            busy.Release();
        }
    }

    /// The phone reported a change to our notification server.
    public async Task OnEventAsync(MapEvent change, CancellationToken cancellation = default)
    {
        if (!change.IsNewMessage || archive.Contains(TextArchive.IdFor(change.Handle))) return;

        await busy.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            // A check may have fetched it while this waited.
            if (archive.Contains(TextArchive.IdFor(change.Handle))) return;

            if (await FetchAsync(change.Handle, change.Folder, null, null, cancellation).ConfigureAwait(false) is SmsMessage message) Keep([message]);
        }
        finally
        {
            busy.Release();
        }
    }

    public bool Handle(NetworkPacket packet)
    {
        switch (packet.Type)
        {
            case PacketType.SmsRequestConversations:
                phone.Deliver(Sms.MessagesPacket(archive.Latest()));
                return true;
            case PacketType.SmsRequestConversation when Sms.ConversationRequestOf(packet) is Sms.ConversationRequest request:
                phone.Deliver(Sms.MessagesPacket(archive.Conversation(request.ThreadId, request.Before, request.Count)));
                return true;
            case PacketType.SmsRequest when Sms.SendRequestOf(packet) is Sms.SendRequest request:
                _ = SendAsync(request);
                return true;
            default:
                return false;
        }
    }

    /// iPhones take one recipient per message, so a group text goes to each person on their own.
    private async Task SendAsync(Sms.SendRequest request)
    {
        List<SmsMessage> sent = [];
        await busy.WaitAsync().ConfigureAwait(false);
        try
        {
            foreach (var address in request.Addresses)
            {
                var handle = await client.SendAsync(address, request.Body).ConfigureAwait(false);
                var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                var message = new SmsMessage(
                    handle is { Length: > 0 } ? TextArchive.IdFor(handle) : now,
                    TextArchive.ThreadFor(address),
                    request.Body,
                    [new SmsAddress(address, NameFor(address))],
                    now,
                    IsIncoming: false);
                sent.Add(message);
            }
        }
        catch (Exception e) when (e is ProtocolException or IOException or ObjectDisposedException)
        {
            System.Diagnostics.Debug.WriteLine($"Could not send the text: {e.Message}");
        }
        finally
        {
            Keep(sent);
            busy.Release();
        }
    }

    /// Archives new messages and shows them in the app.
    private void Keep(IReadOnlyCollection<SmsMessage> messages)
    {
        if (messages.Count == 0) return;

        archive.Add(messages);
        phone.Deliver(Sms.MessagesPacket(messages));
    }

    /// Reads one message, leaving it unread on the phone. Returns null when the phone can't give it.
    /// `wasRead` is the listing's read state, from before reading it changed anything.
    private async Task<SmsMessage?> FetchAsync(string handle, string folder, long? listed, bool? wasRead, CancellationToken cancellation)
    {
        BMessage text;
        try
        {
            text = await client.GetAsync(handle, cancellation).ConfigureAwait(false);
        }
        catch (ProtocolException e)
        {
            System.Diagnostics.Debug.WriteLine($"Could not read message {handle}: {e.Message}");
            return null;
        }

        var isRead = wasRead ?? text.IsRead;
        if (!isRead) await TryAsync(() => client.MarkUnreadAsync(handle, cancellation)).ConfigureAwait(false);

        var incoming = text.Folder.Length > 0 ? text.IsIncoming : !folder.Contains(Map.Sent, StringComparison.OrdinalIgnoreCase);
        var address = incoming ? text.SenderAddress : text.Recipients.FirstOrDefault() ?? "";
        if (address.Length == 0) return null;

        var message = new SmsMessage(
            TextArchive.IdFor(handle),
            TextArchive.ThreadFor(address),
            text.Text,
            [new SmsAddress(address, incoming && text.SenderName.Length > 0 ? text.SenderName : NameFor(address))],
            listed is long date and > 0 ? date : DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
            incoming,
            IsRead: !incoming || isRead);

        return message;
    }

    /// The name this person had on an earlier message, if any.
    private string? NameFor(string address) =>
        archive.Conversation(TextArchive.ThreadFor(address), count: 20).SelectMany(m => m.Addresses).Select(a => a.Name).FirstOrDefault(n => n is not null);

    private static async Task<bool> TryAsync(Func<Task<bool>> attempt)
    {
        try
        {
            return await attempt().ConfigureAwait(false);
        }
        catch (ProtocolException)
        {
            return false;
        }
    }
}
