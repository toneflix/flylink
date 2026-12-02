using System.Buffers.Binary;
using System.Text;

namespace FlyyLink.Core;

/// Apple Notification Center Service: how an iPhone shares its notifications over Bluetooth LE.
/// The phone announces each notification on the Notification Source, we ask for its text on the Control Point,
/// and the answer arrives, possibly in pieces, on the Data Source.
public static class Ancs
{
    public static readonly Guid Service = new("7905f431-b5ce-4e99-a40f-4b1e122d00d0");
    public static readonly Guid NotificationSource = new("9fbf120d-6301-42d9-8c58-25e699a21dbd");
    public static readonly Guid ControlPoint = new("69d1d8f3-45e1-49a8-9821-9bbdfdaad9d9");
    public static readonly Guid DataSource = new("22eac6e9-24d6-4bb5-be44-b36ace7c7bfb");

    /// The longest title and message we ask for.
    public const ushort MaxText = 512;

    public enum Category : byte
    {
        Other,
        IncomingCall,
        MissedCall,
        Voicemail,
        Social,
        Schedule,
        Email,
        News,
        HealthAndFitness,
        BusinessAndFinance,
        Location,
        Entertainment,
    }

    public enum EventKind : byte
    {
        Added,
        Modified,
        Removed,
    }

    [Flags]
    public enum EventFlags : byte
    {
        None = 0,
        Silent = 1,
        Important = 2,
        PreExisting = 4,
        PositiveAction = 8,
        NegativeAction = 16,
    }

    public enum Attribute : byte
    {
        AppIdentifier = 0,
        Title = 1,
        Subtitle = 2,
        Message = 3,
        MessageSize = 4,
        Date = 5,
        PositiveActionLabel = 6,
        NegativeActionLabel = 7,
    }

    private enum Command : byte
    {
        GetNotificationAttributes = 0,
        GetAppAttributes = 1,
        PerformNotificationAction = 2,
    }

    /// The attributes we ask for, in order. Those with a length take a maximum size.
    internal static readonly IReadOnlyList<Attribute> Requested =
    [
        Attribute.AppIdentifier,
        Attribute.Title,
        Attribute.Subtitle,
        Attribute.Message,
        Attribute.Date,
        Attribute.PositiveActionLabel,
        Attribute.NegativeActionLabel,
    ];

    /// One Notification Source event.
    public sealed record Event(EventKind Kind, EventFlags Flags, Category Category, uint Uid)
    {
        public bool Has(EventFlags flag) => (Flags & flag) == flag;

        public static Event? Parse(ReadOnlySpan<byte> data)
        {
            if (data.Length < 8 || data[0] > (byte)EventKind.Removed) return null;

            return new Event((EventKind)data[0], (EventFlags)data[1], (Category)data[2], BinaryPrimitives.ReadUInt32LittleEndian(data[4..]));
        }
    }

    /// Something the Data Source answered.
    public abstract record Answer;

    /// A notification's text.
    public sealed record Attributes(uint Uid, IReadOnlyDictionary<Attribute, string> Values) : Answer
    {
        public string this[Attribute attribute] => Values.GetValueOrDefault(attribute, "");
    }

    /// An app's display name.
    public sealed record AppName(string AppIdentifier, string Name) : Answer;

    public static byte[] GetAttributes(uint uid)
    {
        var command = new List<byte> { (byte)Command.GetNotificationAttributes };
        command.AddRange(LittleEndian(uid));
        foreach (var attribute in Requested)
        {
            command.Add((byte)attribute);
            if (HasMaxLength(attribute)) command.AddRange(LittleEndian(MaxText));
        }

        return [.. command];
    }

    public static byte[] GetAppName(string appIdentifier)
    {
        var command = new List<byte> { (byte)Command.GetAppAttributes };
        command.AddRange(Encoding.UTF8.GetBytes(appIdentifier));
        command.Add(0);
        command.Add(0);

        return [.. command];
    }

    /// The app a Get App Attributes command asks about, or null for other commands.
    public static string? AppIdentifierOf(byte[] command)
    {
        if (command.Length < 2 || command[0] != (byte)Command.GetAppAttributes) return null;

        var end = Array.IndexOf(command, (byte)0, 1);

        return end < 0 ? null : Encoding.UTF8.GetString(command, 1, end - 1);
    }

    /// Presses the notification's positive button (such as Answer) or its negative one (such as Clear or Decline).
    public static byte[] PerformAction(uint uid, bool positive)
    {
        var command = new List<byte> { (byte)Command.PerformNotificationAction };
        command.AddRange(LittleEndian(uid));
        command.Add(positive ? (byte)0 : (byte)1);

        return [.. command];
    }

    /// Actions get no answer on the Data Source.
    public static bool IsAction(byte[] command) => command.Length > 0 && command[0] == (byte)Command.PerformNotificationAction;

    /// The date attribute, "yyyyMMdd'T'HHmmSS" in the phone's local time, as Unix milliseconds.
    public static long? ParseDate(string value)
    {
        if (!DateTime.TryParseExact(value, "yyyyMMdd'T'HHmmss", System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.AssumeLocal, out var date)) return null;

        return new DateTimeOffset(date).ToUnixTimeMilliseconds();
    }

    private static bool HasMaxLength(Attribute attribute) => attribute is Attribute.Title or Attribute.Subtitle or Attribute.Message;

    private static byte[] LittleEndian(uint value)
    {
        var bytes = new byte[4];
        BinaryPrimitives.WriteUInt32LittleEndian(bytes, value);

        return bytes;
    }

    private static byte[] LittleEndian(ushort value)
    {
        var bytes = new byte[2];
        BinaryPrimitives.WriteUInt16LittleEndian(bytes, value);

        return bytes;
    }
}

/// Puts Data Source pieces back together. Answers carry no length, so one is complete once every attribute we asked
/// for has arrived.
public sealed class AncsDataReader
{
    private readonly List<byte> buffer = [];

    /// Adds one piece and returns the answers it completes.
    public IReadOnlyList<Ancs.Answer> Add(ReadOnlySpan<byte> piece)
    {
        buffer.AddRange(piece.ToArray());
        List<Ancs.Answer> answers = [];

        while (buffer.Count > 0)
        {
            var (answer, used) = TryParse([.. buffer]);
            if (used == 0) break;

            buffer.RemoveRange(0, used);
            if (answer is not null) answers.Add(answer);
        }

        return answers;
    }

    /// Drops a half-read answer, such as after the phone reconnects.
    public void Reset() => buffer.Clear();

    /// Returns the answer and how many bytes it used, or zero bytes while it is still incomplete. Unknown data is skipped.
    private static (Ancs.Answer? Answer, int Used) TryParse(byte[] data) => data[0] switch
    {
        0 => ParseNotification(data),
        1 => ParseApp(data),
        _ => (null, data.Length),
    };

    private static (Ancs.Answer?, int) ParseNotification(byte[] data)
    {
        if (data.Length < 5) return (null, 0);

        var uid = BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(1));
        var (values, used) = ReadTuples(data, 5, Ancs.Requested.Count);

        return values is null ? (null, 0) : (new Ancs.Attributes(uid, values), used);
    }

    private static (Ancs.Answer?, int) ParseApp(byte[] data)
    {
        var end = Array.IndexOf(data, (byte)0, 1);
        if (end < 0) return (null, 0);

        var app = Encoding.UTF8.GetString(data, 1, end - 1);
        var (values, used) = ReadTuples(data, end + 1, 1);

        return values is null ? (null, 0) : (new Ancs.AppName(app, values.Values.FirstOrDefault() ?? ""), used);
    }

    private static (Dictionary<Ancs.Attribute, string>? Values, int Used) ReadTuples(byte[] data, int offset, int count)
    {
        var values = new Dictionary<Ancs.Attribute, string>();
        for (var i = 0; i < count; i++)
        {
            if (data.Length < offset + 3) return (null, 0);

            var length = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(offset + 1));
            if (data.Length < offset + 3 + length) return (null, 0);

            values[(Ancs.Attribute)data[offset]] = Encoding.UTF8.GetString(data, offset + 3, length);
            offset += 3 + length;
        }

        return (values, offset);
    }
}
