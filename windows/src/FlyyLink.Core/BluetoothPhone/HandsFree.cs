using System.Text;
using System.Text.RegularExpressions;

namespace FlyyLink.Core;

/// Calls over the Bluetooth Hands-Free Profile, as the hands-free side. Speaks the profile's AT commands with the
/// phone (the audio gateway) and turns its call indicators into the call packets the app already shows.
/// It controls calls and shows who is calling; the call's sound stays on the phone.
public sealed partial class HandsFreeCalls(BluetoothPhone phone, Action<string> send) : IBluetoothPhoneService
{
    /// Hands-free features we offer: caller id and enhanced call status.
    private const int OwnFeatures = 0x04 | 0x20;

    /// How long the phone has to answer a command.
    private static readonly TimeSpan CommandTimeout = TimeSpan.FromSeconds(5);

    /// Final answers to a command besides OK.
    private static readonly string[] Failures = ["ERROR", "NO CARRIER", "BUSY", "NO ANSWER", "+CME ERROR"];

    /// The phone's feature bit for listing calls with AT+CLCC.
    private const int GatewayEnhancedCallStatus = 0x40;

    private enum Stage
    {
        Idle,
        Features,
        IndicatorNames,
        IndicatorValues,
        EventReporting,
        CallerId,
        Ready,
    }

    private readonly StringBuilder received = new();
    private readonly Queue<string> commands = new();
    private readonly Dictionary<string, int> indicators = [];
    private readonly List<string> names = [];
    private readonly object gate = new();
    private Stage stage = Stage.Idle;
    private string? pending;
    private int gatewayFeatures;
    private int call;
    private int setup;
    private string number = "";
    private string? name;
    private bool reported;
    private string? lastReport;
    private int sent;

    /// The caller's name when the phone doesn't send one, such as from its notifications.
    public Func<string?> CallerName { get; set; } = () => null;

    /// Called when setup stalls because the phone stopped answering, so the connection can be dropped and tried again.
    public Action? OnStuck { get; set; }

    /// Called once the link is set up and calls are reported.
    public Action? OnReady { get; set; }

    public bool IsReady
    {
        get
        {
            lock (gate) return stage == Stage.Ready;
        }
    }

    /// Starts setting up the link once the connection is open.
    public void Start()
    {
        lock (gate) stage = Stage.Features;
        Command($"AT+BRSF={OwnFeatures}");
    }

    /// Text the phone sent.
    public void Receive(string text)
    {
        List<string> lines = [];
        lock (gate)
        {
            received.Append(text);
            var all = received.ToString();
            var end = all.LastIndexOfAny(['\r', '\n']);
            if (end < 0) return;

            lines.AddRange(all[..(end + 1)].Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
            received.Clear().Append(all[(end + 1)..]);
        }

        foreach (var line in lines) Line(line);
    }

    public bool Handle(NetworkPacket packet)
    {
        if (!IsReady || Call.RequestOf(packet) is not Call.Request request) return false;

        switch (request.Action)
        {
            case Call.Action.Answer:
                Command("ATA");
                return true;
            case Call.Action.Decline or Call.Action.HangUp:
                Command("AT+CHUP");
                return true;
            case Call.Action.Dial when request.Number is string dialled:
                Command($"ATD{Dialable(dialled)};");
                return true;
            default:
                return false;
        }
    }

    /// Keeps only what a phone number may hold.
    internal static string Dialable(string number) => new(number.Where(c => char.IsAsciiDigit(c) || c is '+' or '*' or '#').ToArray());

    private void Line(string line)
    {
        if (line == "OK" || Failures.Any(f => line.StartsWith(f, StringComparison.Ordinal)))
        {
            Finished(line == "OK");
            return;
        }

        if (line.StartsWith("+BRSF:", StringComparison.Ordinal) && int.TryParse(line[6..].Trim(), out var features))
        {
            lock (gate) gatewayFeatures = features;
        }
        else if (line.StartsWith("+CIND:", StringComparison.Ordinal))
        {
            Indicators(line[6..].Trim());
        }
        else if (line.StartsWith("+CIEV:", StringComparison.Ordinal))
        {
            Changed(line[6..]);
        }
        else if (line.StartsWith("+CLIP:", StringComparison.Ordinal))
        {
            CallerId(line[6..]);
        }
        else if (line.StartsWith("+CLCC:", StringComparison.Ordinal))
        {
            Listed(line[6..]);
        }
    }

    /// The answer to the command in flight: moves setup along, then sends the next command.
    private void Finished(bool ok, int? timedOut = null)
    {
        string? next = null;
        bool ready = false;
        bool dialFailed;
        lock (gate)
        {
            if (pending is null || (timedOut is int number && number != sent)) return;

            dialFailed = !ok && pending?.StartsWith("ATD", StringComparison.Ordinal) == true;
            pending = null;
            switch (stage)
            {
                case Stage.Features:
                    stage = Stage.IndicatorNames;
                    next = "AT+CIND=?";
                    break;
                case Stage.IndicatorNames:
                    stage = Stage.IndicatorValues;
                    next = "AT+CIND?";
                    break;
                case Stage.IndicatorValues:
                    stage = Stage.EventReporting;
                    next = "AT+CMER=3,0,0,1";
                    break;
                case Stage.EventReporting:
                    stage = Stage.CallerId;
                    next = "AT+CLIP=1";
                    break;
                case Stage.CallerId:
                    stage = Stage.Ready;
                    ready = true;
                    if ((gatewayFeatures & GatewayEnhancedCallStatus) != 0) next = "AT+CLCC";
                    break;
            }
        }

        if (dialFailed) phone.Deliver(Call.Ended(""));
        if (next is not null) Command(next, first: true);
        else Send();

        if (!ready) return;

        OnReady?.Invoke();
        Report();
    }

    /// Either the indicator names, such as ("call",(0,1)), or their current values, such as 0,0,1.
    private void Indicators(string text)
    {
        lock (gate)
        {
            if (stage == Stage.IndicatorNames)
            {
                names.Clear();
                names.AddRange(IndicatorName().Matches(text).Select(m => m.Groups[1].Value));
                return;
            }

            var values = text.Split(',');
            for (var i = 0; i < values.Length && i < names.Count; i++)
            {
                if (int.TryParse(values[i].Trim(), out var value)) indicators[names[i]] = value;
            }

            call = indicators.GetValueOrDefault("call");
            setup = indicators.GetValueOrDefault("callsetup", indicators.GetValueOrDefault("call_setup"));
        }
    }

    private void Changed(string text)
    {
        var parts = text.Split(',');
        if (parts.Length < 2 || !int.TryParse(parts[0].Trim(), out var index) || !int.TryParse(parts[1].Trim(), out var value)) return;

        lock (gate)
        {
            if (index < 1 || index > names.Count) return;

            var indicator = names[index - 1];
            indicators[indicator] = value;
            if (indicator == "call") call = value;
            else if (indicator is "callsetup" or "call_setup") setup = value;
            else return;

            if (call == 0 && setup == 0) number = "";
        }

        Report();
    }

    private void CallerId(string text)
    {
        var fields = Fields(text);
        lock (gate)
        {
            if (fields.Count > 0) number = fields[0];
            if (fields.Count > 4 && fields[4].Length > 0) name = fields[4];
        }

        Report();
    }

    /// One call from AT+CLCC: index, direction, status, mode, multiparty, number.
    private void Listed(string text)
    {
        var fields = Fields(text);
        if (fields.Count < 6) return;

        lock (gate) number = fields[5];
        Report();
    }

    /// Tells the app what the call is doing now, once per change: RING repeats caller id every few seconds.
    private void Report()
    {
        var fallback = CallerName();
        NetworkPacket? packet;
        lock (gate)
        {
            if (stage != Stage.Ready) return;

            var caller = name ?? fallback;
            var summary = $"{call}/{setup}/{number}/{caller}";
            if (summary == lastReport) return;

            lastReport = summary;
            packet = (call, setup) switch
            {
                (0, 1) => Call.Event(CallEvent.Ringing, number, caller),
                (1, _) or (0, 2) or (0, 3) => Call.Event(CallEvent.Talking, number, caller),
                _ when reported => Call.Ended(number),
                _ => null,
            };

            reported = call != 0 || setup != 0;
            if (!reported) name = null;
        }

        if (packet is not null) phone.Deliver(packet);
    }

    private void Command(string command, bool first = false)
    {
        lock (gate)
        {
            if (first)
            {
                var rest = commands.ToList();
                commands.Clear();
                commands.Enqueue(command);
                rest.ForEach(commands.Enqueue);
            }
            else
            {
                commands.Enqueue(command);
            }
        }

        Send();
    }

    /// Sends the next command once the one before it is answered.
    private void Send()
    {
        string? next;
        int number;
        lock (gate)
        {
            if (pending is not null || !commands.TryDequeue(out next)) return;

            pending = next;
            number = ++sent;
        }

        send(next + "\r");
        _ = Task.Delay(CommandTimeout).ContinueWith(_ => TimedOut(number), TaskScheduler.Default);
    }

    /// A phone that never answers a command must not hold up the ones after it.
    private void TimedOut(int number)
    {
        bool setup;
        lock (gate) setup = stage != Stage.Ready && sent == number && pending is not null;

        // A late answer would be taken for the next step's, so setup starts over instead.
        if (setup)
        {
            OnStuck?.Invoke();
            return;
        }

        Finished(false, number);
    }

    /// Splits "a",145,,,"b" into its fields without quotes, keeping commas inside quotes.
    internal static List<string> Fields(string text)
    {
        var fields = new List<string>();
        var field = new StringBuilder();
        var quoted = false;
        foreach (var c in text)
        {
            if (c == '"')
            {
                quoted = !quoted;
            }
            else if (c == ',' && !quoted)
            {
                fields.Add(field.ToString().Trim());
                field.Clear();
            }
            else
            {
                field.Append(c);
            }
        }

        fields.Add(field.ToString().Trim());

        return fields;
    }

    [GeneratedRegex("\\(\\s*\"([^\"]+)\"")]
    private static partial Regex IndicatorName();
}
