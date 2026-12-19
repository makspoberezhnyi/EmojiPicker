using System.Text.Json;
using System.Text.Json.Serialization;

namespace EmojiPicker.Core;

public sealed record UsageRecord(
    [property: JsonPropertyName("count")] int Count,
    [property: JsonPropertyName("lastUsed")] DateTimeOffset LastUsed);

public sealed class UsageSnapshot
{
    /// <summary>Upper bound of <see cref="RecencyBoost"/>; keeps usage from overpowering text relevance.</summary>
    public const double MaxBoost = 15.0;

    /// <summary>Time constant of the exponential decay (30 days).</summary>
    internal static readonly TimeSpan DecayTimeConstant = TimeSpan.FromDays(30);

    public IReadOnlyDictionary<string, UsageRecord> Records { get; }

    public UsageSnapshot(IReadOnlyDictionary<string, UsageRecord>? records = null)
    {
        Records = records ?? new Dictionary<string, UsageRecord>();
    }

    public static UsageSnapshot Empty { get; } = new();

    /// <summary>
    /// A bounded 0…15 ranking boost: grows with how often an emoji was picked (saturating at 10 picks) and decays
    /// exponentially over ~30 days since the last pick. A <c>LastUsed</c> in the future counts as "just now".
    /// </summary>
    public double RecencyBoost(string emoji, DateTimeOffset now)
    {
        if (!Records.TryGetValue(emoji, out var record) || record.Count <= 0) return 0;
        var age = Math.Max(0, (now - record.LastUsed).TotalSeconds);
        var decay = Math.Exp(-age / DecayTimeConstant.TotalSeconds);
        var frequency = Math.Min(1.0, Math.Log10(1.0 + record.Count) / Math.Log10(11.0));
        var boost = MaxBoost * (0.4 + 0.6 * frequency) * decay;
        return Math.Min(MaxBoost, Math.Max(0, boost));
    }
}

/// <summary>Remembers which emoji were picked and when, in <c>%APPDATA%\EmojiPicker\usage.json</c>.</summary>
public sealed class UsageStore
{
    private readonly string _path;
    private readonly object _lock = new();
    private Dictionary<string, UsageRecord> _records = new();

    public static string DefaultDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "EmojiPicker");

    public UsageStore(string? path = null)
    {
        _path = path ?? Path.Combine(DefaultDirectory, "usage.json");
        Load();
    }

    private void Load()
    {
        lock (_lock)
        {
            try
            {
                _records = JsonSerializer.Deserialize<Dictionary<string, UsageRecord>>(File.ReadAllText(_path)) ?? new();
            }
            catch
            {
                _records = new();
            }
        }
    }

    /// <summary>Persists the records. The caller must hold the lock.</summary>
    private void SaveLocked()
    {
        try
        {
            var directory = Path.GetDirectoryName(_path);
            if (!string.IsNullOrEmpty(directory)) Directory.CreateDirectory(directory);
            var temp = _path + ".tmp";
            File.WriteAllText(temp, JsonSerializer.Serialize(_records));
            File.Move(temp, _path, overwrite: true);
        }
        catch (Exception ex)
        {
            System.Diagnostics.Debug.WriteLine($"EmojiPicker: failed to save usage data: {ex.Message}");
        }
    }

    public void RecordSelection(string emoji, DateTimeOffset? now = null)
    {
        lock (_lock)
        {
            var count = (_records.TryGetValue(emoji, out var r) ? r.Count : 0) + 1;
            _records[emoji] = new UsageRecord(count, now ?? DateTimeOffset.UtcNow);
            SaveLocked();
        }
    }

    public UsageSnapshot Snapshot()
    {
        lock (_lock) return new UsageSnapshot(new Dictionary<string, UsageRecord>(_records));
    }

    public List<string> RecentEmojis(int limit = 8)
    {
        lock (_lock)
        {
            return _records
                .OrderByDescending(kv => kv.Value.LastUsed)
                .ThenBy(kv => kv.Key, StringComparer.Ordinal)
                .Take(Math.Max(0, limit))
                .Select(kv => kv.Key)
                .ToList();
        }
    }

    public void Reset()
    {
        lock (_lock)
        {
            _records = new();
            SaveLocked();
        }
    }
}
