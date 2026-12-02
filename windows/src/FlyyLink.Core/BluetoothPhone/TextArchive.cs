using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace FlyyLink.Core;

/// Texts kept on this PC for a Bluetooth phone. iPhones only share texts that arrive while connected, so these are
/// what builds the conversation history. Saved to `path` when one is given.
public sealed class TextArchive
{
    /// The most texts kept; the oldest go first.
    public const int Limit = 5000;

    private readonly string? path;
    private readonly Dictionary<long, SmsMessage> messages = [];
    private readonly object gate = new();
    private readonly object saving = new();

    public TextArchive(string? path = null)
    {
        this.path = path;
        Load();
    }

    /// The conversation id for a phone number or email: the same for every way of writing it.
    public static long ThreadFor(string address)
    {
        var normal = Normalize(address);
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(normal));

        return BitConverter.ToInt64(hash, 0) & long.MaxValue;
    }

    /// Digits and a leading plus for numbers; emails in lower case.
    public static string Normalize(string address)
    {
        var trimmed = address.Trim();
        if (trimmed.Contains('@')) return trimmed.ToLowerInvariant();

        var digits = new string(trimmed.Where(char.IsAsciiDigit).ToArray());

        return trimmed.StartsWith('+') ? "+" + digits : digits;
    }

    /// A message id from the phone's handle, which is hex.
    public static long IdFor(string handle) =>
        long.TryParse(handle, System.Globalization.NumberStyles.HexNumber, null, out var id) ? id & long.MaxValue : ThreadFor(handle);

    public bool Contains(long id)
    {
        lock (gate) return messages.ContainsKey(id);
    }

    /// Adds a message, or replaces the one with its id. Returns false when nothing changed.
    public bool Add(SmsMessage message) => Add([message]);

    /// Adds messages and saves once. Returns false when nothing changed.
    public bool Add(IReadOnlyCollection<SmsMessage> added)
    {
        lock (gate)
        {
            var changed = added.Where(m => !messages.TryGetValue(m.Id, out var existing) || existing.ToJson().ToJsonString() != m.ToJson().ToJsonString()).ToList();
            if (changed.Count == 0) return false;

            foreach (var message in changed) messages[message.Id] = message;
            if (messages.Count > Limit)
            {
                foreach (var old in messages.Values.OrderBy(m => m.Date).Take(messages.Count - Limit).ToList()) messages.Remove(old.Id);
            }
        }

        Save();

        return true;
    }

    /// The newest message of every conversation.
    public IReadOnlyList<SmsMessage> Latest()
    {
        lock (gate)
        {
            return messages.Values.GroupBy(m => m.ThreadId).Select(g => g.MaxBy(m => m.Date)!).ToList();
        }
    }

    /// Up to `count` messages of one conversation, newest first, older than `before` when set.
    public IReadOnlyList<SmsMessage> Conversation(long threadId, long? before = null, long? count = null)
    {
        lock (gate)
        {
            return messages.Values
                .Where(m => m.ThreadId == threadId && (before is not long b || m.Date < b))
                .OrderByDescending(m => m.Date)
                .Take((int)Math.Clamp(count ?? 50, 1, 500))
                .ToList();
        }
    }

    private void Load()
    {
        if (path is null || !File.Exists(path)) return;

        try
        {
            if (JsonNode.Parse(File.ReadAllText(path)) is not JsonArray list) return;

            foreach (var message in list.OfType<JsonObject>().Select(SmsMessage.FromJson).OfType<SmsMessage>()) messages[message.Id] = message;
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
            System.Diagnostics.Debug.WriteLine($"Could not read saved texts: {e.Message}");
        }
    }

    private void Save()
    {
        if (path is null) return;

        lock (saving)
        {
            string json;
            lock (gate) json = new JsonArray(messages.Values.Select(m => (JsonNode)m.ToJson()).ToArray()).ToJsonString();

            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                File.WriteAllText(path + ".tmp", json);
                File.Move(path + ".tmp", path, overwrite: true);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                System.Diagnostics.Debug.WriteLine($"Could not save texts: {e.Message}");
            }
        }
    }
}
