namespace EmojiPicker.Core.Tests;

public sealed class UsageStoreTests : IDisposable
{
    private readonly string _path = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
    private readonly UsageStore _store;

    public UsageStoreTests() => _store = new UsageStore(_path);

    public void Dispose()
    {
        try { File.Delete(_path); } catch { }
    }

    private static UsageSnapshot Snapshot(params (string Emoji, int Count, DateTimeOffset LastUsed)[] records) =>
        new(records.ToDictionary(r => r.Emoji, r => new UsageRecord(r.Count, r.LastUsed)));

    [Fact]
    public void RecordingSelections()
    {
        var now = DateTimeOffset.UtcNow;
        _store.RecordSelection("🔥", now);
        _store.RecordSelection("🍕", now.AddHours(1));
        var snapshot = new UsageStore(_path).Snapshot();
        Assert.Equal(2, snapshot.Records.Count);
        Assert.Equal(1, snapshot.Records["🔥"].Count);
        Assert.Equal(1, snapshot.Records["🍕"].Count);
    }

    [Fact]
    public void RecentEmojisOrdering()
    {
        var now = DateTimeOffset.UtcNow;
        _store.RecordSelection("🔥", now);
        _store.RecordSelection("🍕", now.AddHours(1));
        _store.RecordSelection("🔥", now.AddHours(2));
        Assert.Equal(["🔥", "🍕"], _store.RecentEmojis(2));
    }

    [Fact]
    public void RecencyBoost()
    {
        var now = DateTimeOffset.UtcNow;
        var snapshot = Snapshot(("🔥", 1, now), ("🍕", 1, now.AddDays(-31)));
        var recent = snapshot.RecencyBoost("🔥", now);
        var old = snapshot.RecencyBoost("🍕", now);
        Assert.True(recent > old);
        Assert.True(old > 0);
        Assert.True(recent <= 15.0);
    }

    [Fact]
    public void RecencyBoostIsBoundedAndHandlesEdgeCases()
    {
        var now = DateTimeOffset.UtcNow;
        var snapshot = Snapshot(("🔥", 10_000, now), ("🍕", 3, now.AddHours(1)));
        Assert.True(snapshot.RecencyBoost("🔥", now) <= 15.0);
        Assert.True(snapshot.RecencyBoost("🍕", now) > 0);
        Assert.True(snapshot.RecencyBoost("🍕", now) <= 15.0);
        Assert.Equal(0, snapshot.RecencyBoost("🚀", now));
    }

    [Fact]
    public void MoreFrequentUseBoostsMore()
    {
        var now = DateTimeOffset.UtcNow;
        var snapshot = Snapshot(("🔥", 8, now), ("🍕", 1, now));
        Assert.True(snapshot.RecencyBoost("🔥", now) > snapshot.RecencyBoost("🍕", now));
    }

    [Fact]
    public void SavingCreatesMissingParentDirectories()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        var nested = Path.Combine(root, "a", "b", "usage.json");
        try
        {
            new UsageStore(nested).RecordSelection("🔥");
            Assert.True(File.Exists(nested));
            Assert.Equal(1, new UsageStore(nested).Snapshot().Records["🔥"].Count);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void Reset()
    {
        _store.RecordSelection("🔥");
        _store.Reset();
        Assert.Empty(_store.Snapshot().Records);
        Assert.Equal("{}", File.ReadAllText(_path));
    }
}
