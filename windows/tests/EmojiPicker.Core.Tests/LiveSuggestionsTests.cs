namespace EmojiPicker.Core.Tests;

public class LiveSuggestionsTests
{
    private readonly EmojiMatcher _matcher = new([
        new("🔥", "fire", ["fire", "flame", "hot", "lit"], ["lit", "heat"], 100),
        new("🍕", "pizza", ["pizza", "slice", "food"], ["pizza"], 96),
        new("😂", "face with tears of joy", ["laugh", "funny"], ["lmao", "lol"], 100),
        new("🤣", "rolling on the floor laughing", ["laugh"], ["lmao", "rofl"], 96),
        new("🎉", "party popper", ["party", "congrats", "tada"], ["congrats", "gratz"], 98),
        new("😊", "smiling face with smiling eyes", ["smile", "happy"], ["happy"], 96),
        new("🚀", "rocket", ["rocket", "launch"], popularity: 97),
        new("👍", "thumbs up", ["good", "like", "yes", "approve", "the", "and", "with", "that"], popularity: 100),
        new("💯", "hundred points", ["100", "hundred", "perfect"], popularity: 90),
        new("🦫", "beaver", ["dam"], popularity: 20),
        new("🦝", "raccoon", ["trash", "bandit"], ["rocky"], 20),
        new("🏴", "black flag", ["pirate"], popularity: 30),
    ]);

    private List<string> Live(string word) => _matcher.LiveSuggestions(word).Select(m => m.Entry.Emoji).ToList();
    private string? First(string word) => Live(word).FirstOrDefault();

    [Fact]
    public void TriggersOnExactKeywordsAndAliases()
    {
        Assert.Equal("🔥", First("fire"));
        Assert.Equal("🍕", First("pizza"));
        Assert.Equal("🎉", First("congrats"));
        Assert.Equal("😊", First("happy"));
        Assert.Equal("🚀", First("rocket"));
    }

    [Fact]
    public void ThreeLetterSlangStillTriggers()
    {
        Assert.Equal("😂", First("lol"));
        Assert.Equal("🔥", First("hot"));
        Assert.Equal("🔥", First("lit"));
    }

    [Fact] public void LmaoReturnsEveryLaughingEmojiBestFirst() => Assert.Equal(["😂", "🤣"], Live("lmao"));

    [Fact]
    public void IsCaseAndDiacriticInsensitive()
    {
        Assert.Equal("🔥", First("FIRE"));
        Assert.Equal("🍕", First("Pizza"));
    }

    [Fact]
    public void ExactNameTriggersEvenForLowPopularityEmoji()
    {
        Assert.Equal(["🦫"], Live("beaver"));
        Assert.Equal(["🦝"], Live("raccoon"));
    }

    [Fact]
    public void WordsUnderThreeCharactersNeverTrigger()
    {
        var tiny = new EmojiMatcher([new("👍", "ok", ["ok", "hi", "no", "up"], popularity: 100)]);
        foreach (var word in new[] { "ok", "hi", "no", "up", "go", "a", "" }) Assert.Empty(tiny.LiveSuggestions(word));
    }

    [Fact]
    public void CommonProseStopWordsDoNotTrigger()
    {
        foreach (var word in new[] { "the", "and", "good", "with", "that", "like", "yes" }) Assert.Empty(Live(word));
        Assert.NotEmpty(_matcher.Match("good"));
        Assert.NotEmpty(_matcher.Match("the"));
    }

    [Fact]
    public void StopWordListDoesNotShadowTheWordsWeWantLive()
    {
        var wanted = ("thanks please sorry hello check tired heart love happy sad cry fire pizza coffee rocket party congrats " +
            "lmao lol cat dog star sun moon rain snow cool wow angry sleep money cash music game idea magic bug car " +
            "home house beer wine cake burger taco sushi skull ghost poop clown brain thumbs clap pray eyes hug kiss " +
            "wink salute shrug gift trophy crown gem beach plane flower rose tree rainbow ocean spicy vibe lit goat " +
            "sus nerd sick dead rip 100 omg wtf hot thx pls").Split(' ');
        foreach (var word in wanted)
        {
            Assert.False(LiveSuggestionPolicy.StopWords.Contains(word), $"{word} is wrongly a stop word");
            Assert.True(word.Length >= LiveSuggestionPolicy.MinimumWordLength, word);
        }
    }

    [Fact]
    public void DropsPrefixSubstringAndFuzzyHits()
    {
        foreach (var word in new[] { "pizz", "rocke", "piza", "pzza", "grats", "fir", "firee" }) Assert.Empty(Live(word));
        Assert.Equal("🍕", _matcher.Match("piza")[0].Entry.Emoji);
        Assert.Equal("🚀", _matcher.Match("rocke")[0].Entry.Emoji);
    }

    [Fact]
    public void LowPopularityKeywordHitIsDroppedUnlessExactName()
    {
        Assert.Empty(Live("dam"));
        Assert.Empty(Live("bandit"));
        Assert.Empty(Live("rocky"));
        Assert.Empty(Live("pirate"));
    }

    [Fact]
    public void MultiWordAndPunctuatedInputDoesNotTrigger()
    {
        Assert.Empty(Live("fire pizza"));
        Assert.Empty(Live("don't"));
    }

    [Fact]
    public void RespectsLimitAndUsageBoost()
    {
        Assert.Single(_matcher.LiveSuggestions("lmao", limit: 1));
        Assert.Empty(_matcher.LiveSuggestions("lmao", limit: 0));
        var now = DateTimeOffset.UtcNow;
        var usage = new UsageSnapshot(new Dictionary<string, UsageRecord> { ["🤣"] = new(10, now) });
        Assert.Equal("🤣", _matcher.LiveSuggestions("lmao", usage, now: now)[0].Entry.Emoji);
    }

    [Fact]
    public void NumbersAreMatchedExactlyLikeWords()
    {
        Assert.Equal("💯", First("100"));
        Assert.Empty(Live("1000"));
    }

    [Fact]
    public void RealCatalogTriggersOnTheWordsPeopleExpect()
    {
        var expected = ("fire pizza heart lmao congrats coffee rocket happy love lol thanks sorry hello please tired sad cry " +
            "party cat dog star sun moon rain snow cool wow angry sleep money cash music game idea magic bug car " +
            "home house beer wine cake burger taco sushi skull ghost poop clown brain thumbs clap pray eyes hug kiss " +
            "wink salute shrug gift trophy crown gem beach plane flower rose tree rainbow ocean spicy vibe lit goat " +
            "sus nerd sick dead rip hot omg wtf thx pls check").Split(' ');
        var missing = expected.Where(w => Catalog.Matcher.LiveSuggestions(w).Count == 0).ToList();
        Assert.True(missing.Count == 0, "should suggest something live: " + string.Join(", ", missing));
        Assert.Equal("🔥", Catalog.Matcher.LiveSuggestions("fire")[0].Entry.Emoji);
        Assert.Equal("🍕", Catalog.Matcher.LiveSuggestions("pizza")[0].Entry.Emoji);
    }

    [Fact]
    public void RealCatalogStaysQuietOnOrdinaryProse()
    {
        var sentence = ("the quick plan is that we can make sure they have something to look at this and tell you what they will do " +
            "when it is ready because there are more things than any of us could know about with some good work").Split(' ');
        var noisy = sentence.Where(w => Catalog.Matcher.LiveSuggestions(w).Count > 0).ToList();
        Assert.True(noisy.Count == 0, "ordinary prose triggered live suggestions for: " + string.Join(", ", noisy));
    }
}
