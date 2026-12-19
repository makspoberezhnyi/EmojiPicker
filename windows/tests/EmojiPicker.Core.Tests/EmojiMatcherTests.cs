namespace EmojiPicker.Core.Tests;

internal static class Catalog
{
    public static readonly List<EmojiEntry> All = EmojiCatalog.LoadBundled();
    public static readonly List<EmojiEntry> Renderable = EmojiCatalog.Renderable(All);
    public static readonly EmojiMatcher Matcher = new(Renderable);
}

public class EmojiMatcherTests
{
    private readonly EmojiMatcher _matcher = new([
        new("🔥", "fire", ["fire", "flame"], ["flame"], 90),
        new("🍕", "pizza", ["pizza", "slice"], popularity: 80),
        new("❤️", "heart", ["heart", "love"], popularity: 100),
        new("🚀", "rocket", ["rocket", "space"], popularity: 70),
        new("☕", "coffee", ["coffee", "cafe", "tea"], popularity: 60),
    ]);

    private string? First(string query) => _matcher.Match(query).FirstOrDefault()?.Entry.Emoji;

    [Fact] public void EmptyQuery() => Assert.Empty(_matcher.Match(""));
    [Fact] public void ExactKeywordMatch() => Assert.Equal("🔥", First("fire"));
    [Fact] public void ExactAliasMatch() => Assert.Equal("🔥", First("flame"));
    [Fact] public void PrefixMatch() => Assert.Equal("🔥", First("fir"));
    [Fact] public void FuzzyMatch() => Assert.Equal("🍕", First("piza"));
    [Fact] public void CaseInsensitiveMatch() => Assert.Equal("🔥", First("FIRE"));
    [Fact] public void AbbreviationMatch() => Assert.Equal("🍕", First("pzza"));
    [Fact] public void PopularityTieBreaker() => Assert.Equal("❤️", First("love"));

    [Fact]
    public void DiacriticInsensitiveMatch()
    {
        Assert.Equal("☕", First("café"));
        Assert.Equal("☕", First("cafe"));
    }

    [Fact]
    public void RecencyBoost()
    {
        var now = DateTimeOffset.UtcNow;
        var usage = new UsageSnapshot(new Dictionary<string, UsageRecord> { ["🔥"] = new(1, now.AddDays(-1)) });
        var results = _matcher.Match("fire", usage, now: now);
        Assert.Equal("🔥", results[0].Entry.Emoji);
        Assert.True(results[0].Score > 0.5);
    }

    [Fact] public void LimitParameter() => Assert.Equal(2, _matcher.Match("e", limit: 2).Count);

    [Fact]
    public void CatalogJsonDecoding()
    {
        var entries = EmojiCatalog.Decode("""
            { "schemaVersion": 1, "emojis": [ { "emoji": "🔥", "name": "fire", "keywords": ["fire", "flame"], "aliases": ["flame"], "popularity": 90 } ] }
            """);
        Assert.Equal("🔥", entries[0].Emoji);
    }

    [Fact]
    public void BundledCatalog()
    {
        Assert.NotEmpty(Catalog.All);
        var matcher = new EmojiMatcher(Catalog.All);
        foreach (var name in new[] { "fire", "pizza", "heart" }) Assert.NotEmpty(matcher.Match(name));
    }

    [Fact]
    public void UnrelatedQueryReturnsNothing()
    {
        Assert.Empty(_matcher.Match("zzzzzz"));
        Assert.Empty(_matcher.Match("qwertyuiop"));
    }

    [Fact]
    public void WeakFuzzyMatchesAreDiscarded()
    {
        Assert.Empty(_matcher.Match("xylo"));
        Assert.Empty(_matcher.Match("pxzxa"));
    }

    [Fact]
    public void ExactKeywordBeatsExactAliasBeatsPrefix()
    {
        var results = new EmojiMatcher([
            new("🅰️", "alpha", ["zoom"], [], 10),
            new("🅱️", "beta", ["x"], ["zoom"], 99),
            new("🅾️", "zoomer", [], [], 99),
            new("🆎", "big zoom lens", [], [], 99),
        ]).Match("zoom");
        Assert.Equal(["🅰️", "🅱️", "🅾️", "🆎"], results.Select(r => r.Entry.Emoji));
        Assert.Equal(100, results[0].Score);
        Assert.Equal(94, results[1].Score);
        Assert.InRange(results[2].Score, 75, 88);
        Assert.InRange(results[3].Score, 62, 72);
    }

    [Fact]
    public void PopularityBreaksTiesThenName()
    {
        var results = new EmojiMatcher([
            new("🅱️", "bravo", ["nice"], popularity: 10),
            new("🅰️", "alpha", ["nice"], popularity: 10),
            new("🅾️", "omega", ["nice"], popularity: 80),
        ]).Match("nice");
        Assert.Equal(["omega", "alpha", "bravo"], results.Select(r => r.Entry.Name));
    }

    [Fact]
    public void UsageBoostIsBoundedAndReordersEqualMatches()
    {
        var now = DateTimeOffset.UtcNow;
        var usage = new UsageSnapshot(new Dictionary<string, UsageRecord> { ["🅱️"] = new(50, now) });
        var results = new EmojiMatcher([
            new("🅰️", "alpha", ["nice"], popularity: 90),
            new("🅱️", "beta", ["nice"], popularity: 10),
        ]).Match("nice", usage, now: now);
        Assert.Equal("🅱️", results[0].Entry.Emoji);
        Assert.True(results[0].Score - 100 <= 15.0);
    }

    [Fact]
    public void MultiWordQuery()
    {
        var matcher = new EmojiMatcher([new("🚒", "fire engine", [], popularity: 15)]);
        Assert.Equal("🚒", matcher.Match("fire engine").FirstOrDefault()?.Entry.Emoji);
        Assert.Equal("🚒", matcher.Match("engine fire").FirstOrDefault()?.Entry.Emoji);
        Assert.Empty(matcher.Match("fire pizza"));
    }

    [Fact]
    public void BundledCatalogFindsCuratedEmojis()
    {
        var matcher = new EmojiMatcher(Catalog.All);
        Assert.Equal("🔥", matcher.Match("fire")[0].Entry.Emoji);
        Assert.Equal("🍕", matcher.Match("pizza")[0].Entry.Emoji);
        Assert.Equal("☕", matcher.Match("café")[0].Entry.Emoji);
        Assert.Equal("☕", matcher.Match("cafe")[0].Entry.Emoji);
        Assert.Empty(matcher.Match("zzzzzz"));
    }

    [Fact]
    public void BundledCatalogHasExpectedShape()
    {
        Assert.True(Catalog.All.Count > 1000);
        Assert.Equal(Catalog.All.Count, Catalog.All.Select(e => e.Emoji).Distinct().Count());
    }

    [Fact]
    public void BareArrayCatalogIsAccepted()
    {
        var entries = EmojiCatalog.Decode("""[{"emoji":"🔥","name":"fire","keywords":["fire"]}]""");
        Assert.Single(entries);
        Assert.Equal(50, entries[0].Popularity);
    }

    [Fact]
    public void WeakMatchesAreDroppedWhenAStrongMatchExists()
    {
        var results = new EmojiMatcher([
            new("🐈", "cat", [], popularity: 15),
            new("🪪", "identification card", [], popularity: 15),
            new("🚗", "car", [], popularity: 15),
            new("😿", "crying cat face", [], popularity: 15),
        ]).Match("cat");
        Assert.Equal(["🐈", "😿"], results.Select(r => r.Entry.Emoji));
    }

    [Fact]
    public void TypoStillFindsEmojiWhenNothingBetterMatched()
    {
        var results = new EmojiMatcher([
            new("❤️", "heart", [], popularity: 15),
            new("📊", "bar chart", [], popularity: 15),
        ]).Match("hart");
        Assert.Contains("❤️", results.Select(r => r.Entry.Emoji));
    }

    [Fact]
    public void BundledRocketReturnsOnlyTheRocket()
    {
        var results = new EmojiMatcher(Catalog.All).Match("rocket").Select(r => r.Entry.Emoji).ToList();
        Assert.Equal("🚀", results[0]);
        Assert.DoesNotContain("🚗", results);
    }

    [Fact]
    public void RenderableFilterDropsPlainPictographsButKeepsRealEmoji()
    {
        var all = Catalog.All.Concat([new EmojiEntry("🛱", "oncoming fire engine"), new EmojiEntry("🌢", "black droplet")]).ToList();
        var renderable = EmojiCatalog.Renderable(all);
        Assert.True(renderable.Count < all.Count);
        Assert.True(renderable.Count > 1000);
        var emojis = renderable.Select(e => e.Emoji).ToHashSet();
        foreach (var kept in new[] { "🔥", "🍕", "❤️", "🚀", "☕", "👍", "🎉", "🐛", "✅" }) Assert.Contains(kept, emojis);
        Assert.DoesNotContain("🛱", emojis);
        Assert.DoesNotContain("🌢", emojis);
        Assert.All(renderable, e => Assert.True(e.IsRenderableEmoji));
    }
}
