namespace FlyyLink.Core;

/// An iPhone's notifications over ANCS, turned into the phone notification packets the app already shows.
/// Ringing calls become call packets instead, unless the hands-free link reports calls.
public sealed class AncsNotifications(BluetoothPhone phone, Func<byte[], Task<bool>> writeControlPoint) : IBluetoothPhoneService
{
    /// How long to wait for the phone to answer one request before moving on.
    private static readonly TimeSpan AnswerTimeout = TimeSpan.FromSeconds(5);

    private readonly AncsDataReader reader = new();
    private readonly Dictionary<uint, Ancs.Event> events = [];
    private readonly Dictionary<uint, PhoneNotification> shown = [];
    private readonly Dictionary<uint, (string Positive, string Negative)> labels = [];
    private readonly Dictionary<string, string> appNames = [];
    private readonly List<Ancs.Attributes> waitingForName = [];
    private readonly Queue<byte[]> commands = new();
    private readonly object gate = new();
    private TaskCompletionSource? answered;
    private bool pumping;
    private uint? ringing;
    private string? caller;

    /// True while another service, such as hands-free, reports this phone's calls.
    public Func<bool> CallsElsewhere { get; set; } = () => false;

    /// The name on the ringing call's notification, which hands-free calls lack.
    public string? CallerName
    {
        get
        {
            lock (gate) return caller;
        }
    }

    /// The Bluetooth LE link dropped: a call it reported as ringing is over as far as the app can tell.
    public void Stop()
    {
        bool wasRinging;
        lock (gate)
        {
            wasRinging = ringing is not null;
            ringing = null;
            caller = null;
        }

        if (wasRinging && !CallsElsewhere()) phone.Deliver(Call.Ended(""));
    }

    /// A Notification Source event arrived.
    public void OnNotificationSource(ReadOnlySpan<byte> data)
    {
        if (Ancs.Event.Parse(data) is not Ancs.Event notice) return;

        if (notice.Kind == Ancs.EventKind.Removed)
        {
            Removed(notice.Uid);
            return;
        }

        lock (gate) events[notice.Uid] = notice;
        Enqueue(Ancs.GetAttributes(notice.Uid));
    }

    /// A Data Source piece arrived.
    public void OnDataSource(ReadOnlySpan<byte> data)
    {
        IReadOnlyList<Ancs.Answer> answers;
        lock (gate) answers = reader.Add(data);

        foreach (var answer in answers)
        {
            switch (answer)
            {
                case Ancs.Attributes attributes:
                    Arrived(attributes);
                    break;
                case Ancs.AppName app:
                    Named(app);
                    break;
            }

            TaskCompletionSource? waiting;
            lock (gate) waiting = answered;
            waiting?.TrySetResult();
        }
    }

    public bool Handle(NetworkPacket packet)
    {
        switch (packet.Type)
        {
            case PacketType.NotificationRequest when packet.GetBool("request") == true:
                Resend();
                return true;
            case PacketType.NotificationRequest when packet.GetString("cancel") is string id && uint.TryParse(id, out var uid):
                Enqueue(Ancs.PerformAction(uid, positive: false));
                return true;
            case PacketType.NotificationAction when NotificationAction.FromPacket(packet) is NotificationAction action && uint.TryParse(action.Id, out var pressed):
                bool positive;
                lock (gate) positive = labels.TryGetValue(pressed, out var known) && known.Positive == action.Action;
                Enqueue(Ancs.PerformAction(pressed, positive));
                return true;
            case PacketType.CallRequest:
                return Respond(Call.RequestOf(packet));
            default:
                return false;
        }
    }

    private bool Respond(Call.Request? request)
    {
        uint? call;
        lock (gate) call = ringing;
        if (call is not uint uid || request is null || CallsElsewhere()) return false;

        switch (request.Action)
        {
            case Call.Action.Answer:
                Enqueue(Ancs.PerformAction(uid, positive: true));
                return true;
            case Call.Action.Decline or Call.Action.HangUp:
                Enqueue(Ancs.PerformAction(uid, positive: false));
                return true;
            default:
                return false;
        }
    }

    private void Removed(uint uid)
    {
        bool wasCall;
        bool wasShown;
        lock (gate)
        {
            events.Remove(uid);
            labels.Remove(uid);
            wasShown = shown.Remove(uid);
            wasCall = ringing == uid;
            if (wasCall)
            {
                ringing = null;
                caller = null;
            }
        }

        if (wasCall && !CallsElsewhere()) phone.Deliver(Call.Ended(""));
        if (wasShown) phone.Deliver(PhoneNotification.CancelPacket(uid.ToString()));
    }

    private void Arrived(Ancs.Attributes attributes)
    {
        var app = attributes[Ancs.Attribute.AppIdentifier];
        bool named;
        lock (gate)
        {
            named = appNames.ContainsKey(app) || app.Length == 0;
            if (!named) waitingForName.Add(attributes);
        }

        if (named) Present(attributes);
        else Enqueue(Ancs.GetAppName(app));
    }

    private void Named(Ancs.AppName app)
    {
        List<Ancs.Attributes> ready;
        lock (gate)
        {
            appNames[app.AppIdentifier] = app.Name;
            ready = waitingForName.Where(a => a[Ancs.Attribute.AppIdentifier] == app.AppIdentifier).ToList();
            waitingForName.RemoveAll(ready.Contains);
        }

        foreach (var attributes in ready) Present(attributes);
    }

    /// An app's name never came, so its notifications show without it.
    private void Unanswered(byte[] command)
    {
        if (Ancs.AppIdentifierOf(command) is not string app) return;

        List<Ancs.Attributes> held;
        lock (gate)
        {
            held = waitingForName.Where(a => a[Ancs.Attribute.AppIdentifier] == app).ToList();
            waitingForName.RemoveAll(held.Contains);
        }

        foreach (var attributes in held) Present(attributes);
    }

    private void Present(Ancs.Attributes attributes)
    {
        Ancs.Event? notice;
        string appName;
        lock (gate)
        {
            notice = events.GetValueOrDefault(attributes.Uid);
            appName = appNames.GetValueOrDefault(attributes[Ancs.Attribute.AppIdentifier], "");
        }

        // Removed before its text arrived.
        if (notice is null) return;

        var title = attributes[Ancs.Attribute.Title];
        if (notice.Category == Ancs.Category.IncomingCall)
        {
            Ring(attributes.Uid, title);
            return;
        }

        var positive = notice.Has(Ancs.EventFlags.PositiveAction) ? attributes[Ancs.Attribute.PositiveActionLabel] : "";
        var negative = notice.Has(Ancs.EventFlags.NegativeAction) ? attributes[Ancs.Attribute.NegativeActionLabel] : "";
        var subtitle = attributes[Ancs.Attribute.Subtitle];
        var message = attributes[Ancs.Attribute.Message];
        var note = new PhoneNotification(
            attributes.Uid.ToString(),
            appName.Length > 0 ? appName : "iPhone",
            title,
            subtitle.Length > 0 ? $"{subtitle}\n{message}" : message,
            Ancs.ParseDate(attributes[Ancs.Attribute.Date]) ?? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
            IsClearable: negative.Length > 0,
            Silent: notice.Has(Ancs.EventFlags.Silent) || notice.Has(Ancs.EventFlags.PreExisting),
            Actions: positive.Length > 0 ? [positive] : null);

        lock (gate)
        {
            shown[attributes.Uid] = note;
            labels[attributes.Uid] = (positive, negative);
        }

        phone.Deliver(note.ToPacket());
    }

    private void Ring(uint uid, string name)
    {
        lock (gate)
        {
            ringing = uid;
            caller = name.Length > 0 ? name : null;
        }

        if (!CallsElsewhere()) phone.Deliver(Call.Event(CallEvent.Ringing, "", caller));
    }

    /// Sends everything showing again, quietly, for a computer that just asked.
    private void Resend()
    {
        List<PhoneNotification> notes;
        lock (gate) notes = [.. shown.Values];

        foreach (var note in notes) phone.Deliver((note with { Silent = true }).ToPacket());
    }

    private void Enqueue(byte[] command)
    {
        lock (gate)
        {
            commands.Enqueue(command);
            if (pumping) return;

            pumping = true;
        }

        _ = Task.Run(PumpAsync);
    }

    /// Sends commands one at a time: the phone answers them in order, and answers carry no request id.
    private async Task PumpAsync()
    {
        while (true)
        {
            byte[] command;
            TaskCompletionSource waiting = new(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (gate)
            {
                if (!commands.TryDequeue(out command!))
                {
                    pumping = false;
                    answered = null;
                    return;
                }

                answered = waiting;
            }

            var expectsAnswer = !Ancs.IsAction(command);
            bool written;
            try
            {
                written = await writeControlPoint(command).ConfigureAwait(false);
            }
            catch (Exception e)
            {
                System.Diagnostics.Debug.WriteLine($"ANCS write failed: {e.Message}");
                written = false;
            }

            if (!expectsAnswer) continue;

            if (!written || await Task.WhenAny(waiting.Task, Task.Delay(AnswerTimeout)).ConfigureAwait(false) != waiting.Task)
            {
                lock (gate) reader.Reset();
                Unanswered(command);
            }
        }
    }
}
