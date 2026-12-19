using System.Text;

namespace EmojiPicker.Core.Tests;

/// <summary>The complete Unicode + CLDR catalog: size, flags, buildings, hands, letters, phrases, skin tones, quiet prose.</summary>
public class FullCatalogTests
{
    private static EmojiMatcher M => Catalog.Matcher;
    private static List<string> Search(string query, int limit = 12) => M.Match(query, limit: limit).Select(m => m.Entry.Emoji).ToList();
    private static List<string> Live(string word) => M.LiveSuggestions(word).Select(m => m.Entry.Emoji).ToList();
    private static string? First(List<string> list) => list.FirstOrDefault();
    private static int[] Scalars(string s) => s.EnumerateRunes().Select(r => r.Value).ToArray();

    // Size & renderability

    [Fact]
    public void BundledCatalogIsTheFullRgiSet()
    {
        var renderable = Catalog.Renderable;
        Assert.True(renderable.Count >= 1_700);
        Assert.Equal(Catalog.All.Count, renderable.Count);
        Assert.Equal(renderable.Count, renderable.Select(e => e.Emoji).Distinct().Count());
        var toneCapable = renderable.Where(e => e.SkinTones.Count > 0).ToList();
        Assert.True(toneCapable.Count >= 130);
        Assert.All(toneCapable, e => Assert.Equal(5, e.SkinTones.Count));
        Assert.True(renderable.Count + toneCapable.Count * 5 >= 2_500);
    }

    [Fact]
    public void EveryCountryFlagIsRenderableAndSearchable()
    {
        var flags = Catalog.Renderable.Where(e =>
        {
            var s = Scalars(e.Emoji);
            return s.Length == 2 && s.All(v => v is >= 0x1F1E6 and <= 0x1F1FF);
        }).ToList();
        Assert.True(flags.Count >= 250);
        Assert.All(flags, e => Assert.True(e.IsRenderableEmoji));
        Assert.All(flags, e => Assert.Contains("flag", e.Keywords));
    }

    [Fact]
    public void RegionalIndicatorPairsAreRenderableButLoneIndicatorsAreNot()
    {
        static bool R(string emoji) => new EmojiEntry(emoji, "x").IsRenderableEmoji;
        Assert.True(R("🇺🇸"));
        Assert.True(R("🇺🇦"));
        Assert.True(R("🏴󠁧󠁢󠁥󠁮󠁧󠁿"));
        Assert.True(R("🏳️‍🌈"));
        Assert.True(R("1️⃣"));
        Assert.False(R("🛱"));
        Assert.False(R(""));
    }

    [Fact]
    public void DecodingStaysBackwardCompatibleWithoutSkinTones()
    {
        var entries = EmojiCatalog.Decode("""{"emojis":[{"emoji":"🔥","name":"fire","keywords":["flame"]},{"emoji":"👍","name":"thumbs up","skinTones":["👍🏻","👍🏼","👍🏽","👍🏾","👍🏿"]}]}""");
        Assert.Empty(entries[0].SkinTones);
        Assert.Equal(50, entries[0].Popularity);
        Assert.Equal(5, entries[1].SkinTones.Count);
    }

    [Fact]
    public void SkinToneVariantsFollowUnicodeFitzpatrickOrder()
    {
        var thumbs = Catalog.Renderable.First(e => e.Emoji == "👍");
        Assert.Equal(["👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"], thumbs.SkinTones);
        int[] tones = [0x1F3FB, 0x1F3FC, 0x1F3FD, 0x1F3FE, 0x1F3FF];
        foreach (var entry in Catalog.Renderable.Where(e => e.SkinTones.Count > 0))
            for (var i = 0; i < 5; i++)
                Assert.Equal([tones[i]], Scalars(entry.SkinTones[i]).Where(v => v is >= 0x1F3FB and <= 0x1F3FF));
    }

    // Flags

    [Fact]
    public void CountryFlagsAreFoundByName()
    {
        Assert.Equal("🇺🇦", First(Search("ukraine")));
        Assert.Equal("🇺🇸", First(Search("usa")));
        Assert.Equal("🇩🇪", First(Search("germany")));
        Assert.Equal("🇵🇱", First(Search("poland")));
        Assert.Contains("🇯🇵", Search("japan"));
        Assert.Equal("🇬🇧", First(Search("united kingdom")));
    }

    [Fact]
    public void FlagAliasesAndIsoCodes()
    {
        Assert.Equal("🇺🇸", First(Search("us")));
        Assert.Equal("🇺🇦", First(Search("ua")));
        Assert.Equal("🇩🇪", First(Search("de")));
        Assert.Equal("🇵🇱", First(Search("pl")));
        Assert.Equal("🇯🇵", First(Search("jp")));
        foreach (var word in new[] { "uk", "britain", "gb" }) Assert.Equal("🇬🇧", First(Search(word)));
        Assert.Equal("🇺🇸", First(Search("america")));
        Assert.Equal("🇦🇪", First(Search("uae")));
        Assert.Equal("🇪🇺", First(Search("eu")));
        Assert.Equal("🇺🇳", First(Search("un")));
        Assert.Contains("🏳️‍🌈", Search("lgbt"));
        Assert.Contains("🏳️‍🌈", Search("pride"));
        Assert.Contains("🏴‍☠️", Search("pirate"));
    }

    [Fact]
    public void FlagKeywordFindsFlags()
    {
        Assert.True(Search("flag", 40).Count(e => Scalars(e).Length == 2) > 10);
        Assert.Contains("🇺🇦", Search("ukraine flag"));
    }

    // Buildings, hands, people, letters

    [Fact]
    public void Buildings()
    {
        Assert.Equal("🏥", First(Search("hospital")));
        Assert.Equal("🏰", First(Search("castle")));
        Assert.Equal("🏢", First(Search("office")));
        Assert.Equal("⛪", First(Search("church")));
        Assert.Equal("🏫", First(Search("school")));
        Assert.Equal("🏦", First(Search("bank")));
        Assert.Equal("🏨", First(Search("hotel")));
        Assert.Contains("🏠", Search("house"));
    }

    [Fact]
    public void HandsAndFingers()
    {
        Assert.Equal("👍", First(Search("thumbs up")));
        Assert.Equal("👏", First(Search("clap")));
        Assert.Equal("👋", First(Search("wave")));
        Assert.Contains("✌️", Search("peace"));
        Assert.Equal("🤞", First(Search("crossed fingers")));
        Assert.Equal("🖕", First(Search("middle finger")));
        Assert.Contains("✊", Search("fist"));
        Assert.Contains("👌", Search("ok"));
        Assert.Contains("🤏", Search("pinch"));
        Assert.NotEmpty(Search("pointing"));
        Assert.Contains("☝️", Search("finger"));
        Assert.Contains("👉", Search("point"));
    }

    [Fact]
    public void PeopleAndProfessions()
    {
        Assert.Contains("🧑‍💻", Search("developer"));
        Assert.Contains("🧑‍⚕️", Search("doctor"));
        Assert.Contains("🧑‍🍳", Search("chef"));
        Assert.Contains("🧑‍🎨", Search("artist"));
        Assert.Equal("🥷", First(Search("ninja")));
        Assert.Contains("🦸", Search("superhero"));
        Assert.Contains("🧑‍🚀", Search("astronaut"));
    }

    [Fact]
    public void LettersAndKeycaps()
    {
        Assert.Equal("🅰️", First(Search("letter a")));
        Assert.Equal("🅱️", First(Search("letter b")));
        Assert.Equal("🆎", First(Search("ab")));
        Assert.Equal("🅾️", First(Search("letter o")));
        Assert.Equal("🔤", First(Search("abc")));
        Assert.Contains("🔠", Search("uppercase"));
        Assert.Contains("🔡", Search("lowercase"));
        Assert.Equal("🆘", First(Search("sos")));
        Assert.Equal("🅿️", First(Search("parking")));
        Assert.Contains("Ⓜ️", Search("metro"));
        Assert.Equal("ℹ️", First(Search("info")));
        Assert.Contains("🆓", Search("free"));
        Assert.Contains("🆒", Search("cool"));
        Assert.Contains("🆕", Search("new"));
        Assert.Contains("🆙", Search("up", 60));
        Assert.Equal("0️⃣", First(Search("zero")));
        Assert.Equal("9️⃣", First(Search("nine")));
        Assert.Equal("7️⃣", First(Search("number 7")));
        Assert.Equal("🔟", First(Search("ten")));
        Assert.Contains("#️⃣", Search("hash"));
        Assert.Contains("*️⃣", Search("asterisk"));
    }

    [Fact]
    public void LiveSuggestionsIncludeSosAndButtons()
    {
        Assert.Equal("🆘", First(Live("sos")));
        Assert.Contains("🚨", Live("sos"));
        Assert.Equal("🆓", First(Live("free")));
        Assert.Equal("🆕", First(Live("new")));
        Assert.Equal("🅿️", First(Live("parking")));
        Assert.Equal("🔤", First(Live("abc")));
        Assert.Equal("🅰️", First(Live("letter a")));
        Assert.Equal("ℹ️", First(Live("info")));
    }

    [Fact]
    public void BroadEverydayWordsAndPluralsTriggerLive()
    {
        string[] words =
        [
            "free", "new", "man", "woman", "boy", "girl", "family", "people", "hand", "hands",
            "building", "buildings", "flag", "flags", "red", "green", "blue", "yellow", "black", "white",
            "soccer", "football", "guitar", "piano", "cheese", "salad", "pasta", "steak", "chocolate",
            "cocktail", "sheep", "sword", "plug", "truck", "boat", "scooter", "island", "bridge",
            "statue", "temple", "store", "speaker", "mute", "recycle",
            "pizzas", "dogs", "cats", "hearts", "stars", "flowers", "cherries", "strawberries", "butterflies",
        ];
        var missing = words.Where(w => Live(w).Count == 0).ToList();
        Assert.True(missing.Count == 0, "should suggest emoji live: " + string.Join(", ", missing));
        Assert.Equal("🍕", First(Live("pizzas")));
        Assert.Equal("🍒", First(Live("cherries")));
        Assert.Equal("⚽", First(Live("soccer")));
        Assert.Equal("🎸", First(Live("guitar")));
        Assert.Equal("🍫", First(Live("chocolate")));
        Assert.Equal("💚", First(Live("green hearts")));
    }

    // Two-word phrases

    [Fact]
    public void BundledCatalogHasTheNewColourHeartsAndPhrases()
    {
        var emojis = M.Entries.Select(e => e.Emoji).ToHashSet();
        foreach (var emoji in new[] { "🩷", "🩵", "🩶", "🤎", "🌭", "🍨", "🐈‍⬛", "🐻‍❄️", "🟢", "🔴", "🔵", "🟡", "🟣", "🟠", "⚫", "⚪" })
            Assert.Contains(emoji, emojis);
    }

    [Theory]
    [InlineData("green heart", "💚")] [InlineData("red heart", "❤️")] [InlineData("orange heart", "🧡")]
    [InlineData("yellow heart", "💛")] [InlineData("blue heart", "💙")] [InlineData("purple heart", "💜")]
    [InlineData("black heart", "🖤")] [InlineData("white heart", "🤍")] [InlineData("pink heart", "🩷")]
    [InlineData("brown heart", "🤎")] [InlineData("grey heart", "🩶")] [InlineData("gray heart", "🩶")]
    [InlineData("broken heart", "💔")] [InlineData("two hearts", "💕")]
    [InlineData("fire heart", "❤️‍🔥")] [InlineData("burning heart", "❤️‍🔥")] [InlineData("heart on fire", "❤️‍🔥")]
    [InlineData("thumbs up", "👍")] [InlineData("thumbs down", "👎")] [InlineData("ice cream", "🍦")]
    [InlineData("hot dog", "🌭")] [InlineData("french fries", "🍟")] [InlineData("birthday cake", "🎂")]
    [InlineData("red flag", "🚩")] [InlineData("mind blown", "🤯")] [InlineData("hot pepper", "🌶️")]
    [InlineData("light bulb", "💡")] [InlineData("alarm clock", "⏰")] [InlineData("clapping hands", "👏")]
    [InlineData("folded hands", "🙏")] [InlineData("waving hand", "👋")] [InlineData("check mark", "✅")]
    [InlineData("cross mark", "❌")] [InlineData("stop sign", "🛑")] [InlineData("money bag", "💰")]
    [InlineData("party popper", "🎉")] [InlineData("black cat", "🐈‍⬛")] [InlineData("polar bear", "🐻‍❄️")]
    [InlineData("water wave", "🌊")]
    [InlineData("green circle", "🟢")] [InlineData("red circle", "🔴")] [InlineData("blue circle", "🔵")]
    [InlineData("yellow circle", "🟡")] [InlineData("purple circle", "🟣")] [InlineData("orange circle", "🟠")]
    [InlineData("black circle", "⚫")] [InlineData("white circle", "⚪")]
    [InlineData("Green Heart", "💚")] [InlineData("heart green", "💚")] [InlineData("thumbs-up", "👍")]
    [InlineData("back arrow", "🔙")]
    public void PhrasesResolveToTheirOwnEmoji(string phrase, string emoji) => Assert.Equal(emoji, First(Live(phrase)));

    [Fact] public void IceCreamIncludesTheBowl() => Assert.Contains("🍨", Live("ice cream"));

    [Fact]
    public void PhraseWordsBypassTheSingleWordStopList()
    {
        Assert.Contains("back", LiveSuggestionPolicy.StopWords);
        Assert.Empty(Live("back"));
    }

    [Theory]
    [InlineData("love pizza")] [InlineData("want pizza")] [InlineData("want heart")] [InlineData("love heart")]
    [InlineData("my pizza")] [InlineData("i love")] [InlineData("really good")]
    [InlineData("hello world")] [InlineData("green banana")] [InlineData("heart heart")] [InlineData("green h")]
    public void NonPhrasesStayQuiet(string text) => Assert.Empty(Live(text));

    [Fact]
    public void SingleWordBehaviourIsUnchanged()
    {
        Assert.Equal("🍕", First(Live("pizza")));
        Assert.Equal("❤️", First(Live("heart")));
        Assert.Equal("🔥", First(Live("fire")));
        Assert.Empty(Live("the"));
        Assert.Empty(Live("good"));
    }

    // Skin tones

    [Fact]
    public void ApplyingASkinTone()
    {
        var entries = Catalog.Renderable;
        var thumbs = entries.First(e => e.Emoji == "👍");
        var technologist = entries.First(e => e.Emoji == "👩‍💻");
        var fire = entries.First(e => e.Emoji == "🔥");
        Assert.Equal("👍🏾", thumbs.Applying(SkinTone.MediumDark).Emoji);
        Assert.Equal("👩🏾‍💻", technologist.Applying(SkinTone.MediumDark).Emoji);
        Assert.Equal("🔥", fire.Applying(SkinTone.MediumDark).Emoji);
        Assert.Equal("👍", thumbs.Applying(SkinTone.None).Emoji);
        foreach (var tone in SkinToneExtensions.All.Where(t => t != SkinTone.None))
            Assert.Equal(thumbs.SkinTones[(int)tone - 1], thumbs.Applying(tone).Emoji);
        var incomplete = new EmojiEntry("👋", "wave", skinTones: ["👋🏻"]);
        Assert.Equal(incomplete, incomplete.Applying(SkinTone.Dark));
    }

    [Fact]
    public void SkinToneEnumShape()
    {
        Assert.Equal([0, 1, 2, 3, 4, 5], SkinToneExtensions.All.Select(t => (int)t));
        Assert.Equal(["👋", "🏻", "🏼", "🏽", "🏾", "🏿"], SkinToneExtensions.All.Select(t => t.Swatch()));
        Assert.Equal(["🖐️", "🖐🏻", "🖐🏼", "🖐🏽", "🖐🏾", "🖐🏿"], SkinToneExtensions.All.Select(t => t.HandSample()));
    }

    [Fact]
    public void PreferredToneAppliesToMatchesAndLiveSuggestions()
    {
        Assert.Equal("👍🏿", M.Match("thumbs up", skinTone: SkinTone.Dark)[0].Entry.Emoji);
        Assert.Equal("🔥", M.Match("fire", skinTone: SkinTone.Dark)[0].Entry.Emoji);
        Assert.Equal("👏🏻", M.LiveSuggestions("clap", skinTone: SkinTone.Light)[0].Entry.Emoji);
        Assert.Equal("👏", M.LiveSuggestions("clap")[0].Entry.Emoji);
        Assert.Equal("👍", M.Match("thumbs up")[0].Entry.Emoji);
    }

    [Fact]
    public void ExplicitToneQueries()
    {
        Assert.Equal("👋🏿", First(Search("dark wave")));
        Assert.Equal("👍🏻", First(Search("light thumbs")));
        Assert.Equal("👏🏽", First(Search("medium clap")));
        Assert.Contains(First(Search("dark fist")), new[] { "✊🏿", "👊🏿" });
        Assert.Equal("🙏🏻", First(Search("light pray")));
        Assert.Equal("👋🏿", First(Search("wave dark")));
        Assert.Equal("👋🏼", First(Search("medium-light wave")));
        Assert.Equal("👋🏾", First(Search("medium dark wave")));
        Assert.Equal("👋🏿", First(Search("dark skin wave")));
        var brown = Search("brown hand");
        Assert.NotEmpty(brown);
        Assert.All(brown, e => Assert.Contains(0x1F3FE, Scalars(e)));
        Assert.Equal("👋🏿", M.Match("dark wave", skinTone: SkinTone.Light)[0].Entry.Emoji);
    }

    [Fact]
    public void ToneWordsNeverHijackRealNames()
    {
        Assert.Equal("💡", First(Search("light bulb")));
        Assert.Equal("🐈‍⬛", First(Search("black cat")));
        Assert.Equal("🖤", First(Search("black heart")));
        Assert.Equal("🤍", First(Search("white heart")));
        Assert.Equal("🤎", First(Search("brown heart")));
        Assert.NotEmpty(Search("dark moon"));
        Assert.All(Search("dark moon"), e => Assert.DoesNotContain(Scalars(e), v => v is >= 0x1F3FB and <= 0x1F3FF));
    }

    [Fact]
    public void UsageOfAToneVariantStillBoostsTheBaseEmoji()
    {
        var now = DateTimeOffset.UtcNow;
        var usage = new UsageSnapshot(new Dictionary<string, UsageRecord> { ["🤝🏾"] = new(8, now) });
        var boosted = M.Match("deal", usage, now: now);
        var plain = M.Match("deal", now: now);
        Assert.Equal("🤝", boosted[0].Entry.Emoji);
        Assert.True(boosted[0].Score > (plain.FirstOrDefault(m => m.Entry.Emoji == "🤝")?.Score ?? double.PositiveInfinity));
    }

    // Live mode stays quiet on prose

    [Fact]
    public void WordsThatShouldTriggerLive()
    {
        string[] words =
        [
            "ukraine", "usa", "germany", "hospital", "castle", "office", "church", "school", "fingers", "wave", "clap",
            "fire", "pizza", "rocket", "astronaut", "ninja", "doctor", "japan", "poland", "france",
        ];
        var missing = words.Where(w => Live(w).Count == 0).ToList();
        Assert.True(missing.Count == 0, "should suggest something live: " + string.Join(", ", missing));
        Assert.Equal(["🇺🇦"], Live("ukraine"));
        Assert.Equal("🇺🇸", First(Live("usa")));
        Assert.Equal("👋", First(Live("wave")));
        Assert.Equal(["🥷"], Live("ninja"));
        Assert.Contains("👍", Live("thumbs up"));
        Assert.Contains("💚", Live("green heart"));
    }

    [Fact]
    public void TwoLetterCodesNeverTriggerLiveButStillSearch()
    {
        foreach (var code in new[] { "us", "in", "it", "at", "to", "no", "is", "by", "do", "go", "me", "my", "so", "as", "be", "am", "id", "de", "fr", "es", "pl", "ua" })
            Assert.Empty(Live(code));
        Assert.Equal("🇺🇸", First(Search("us")));
        Assert.Equal("🇺🇦", First(Search("ua")));
    }

    [Fact]
    public void AbstractClutterWordsStayQuietInProse()
    {
        foreach (var word in new[] { "name", "line", "type", "block", "entry", "order", "style", "level", "simple", "address", "second", "range", "day", "quick" })
            Assert.True(Live(word).Count == 0, $"{word} must not pop up while writing prose, got {string.Join(" ", Live(word))}");
    }

    [Fact]
    public void OrdinaryEnglishGlueSentencesStayQuiet()
    {
        string[] sentences =
        [
            "the quick plan is that we can make sure they have something to look at",
            "it was a very good thing for us and everyone else",
            "she said that they would probably come back after the next part",
        ];
        foreach (var sentence in sentences)
        {
            var words = sentence.Split(' ');
            var noisyWords = words.Where(w => Live(w).Count > 0).ToList();
            var noisyPairs = words.Zip(words.Skip(1), (a, b) => $"{a} {b}").Where(p => Live(p).Count > 0).ToList();
            Assert.True(noisyWords.Count == 0, $"{sentence}: {string.Join(", ", noisyWords)}");
            Assert.True(noisyPairs.Count == 0, $"{sentence}: {string.Join(", ", noisyPairs)}");
        }
    }
}
