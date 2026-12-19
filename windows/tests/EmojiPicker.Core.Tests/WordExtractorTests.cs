namespace EmojiPicker.Core.Tests;

public class WordExtractorTests
{
    private static ExtractedWord? Before(string text, int? caret = null) =>
        WordExtractor.ExtractWordBeforeCaret(text, caret ?? text.Length);

    private static ExtractedWord? Around(string text, int caret) => WordExtractor.ExtractWordAroundCaret(text, caret);

    private static string Apply(string text, InsertionPlan plan) =>
        text.Remove(plan.Range.Location, plan.Range.Length).Insert(plan.Range.Location, plan.Text);

    [Fact]
    public void BasicWordAtEndOfString()
    {
        var result = Before("hello fire")!;
        Assert.Equal("fire", result.Word);
        Assert.False(result.HasTrailingWhitespace);
        Assert.Equal(new TextSpan(6, 4), result.Range);
    }

    [Fact]
    public void SingleTrailingSpace()
    {
        var result = Before("hello fire ")!;
        Assert.Equal("fire", result.Word);
        Assert.True(result.HasTrailingWhitespace);
        Assert.Equal(new TextSpan(6, 4), result.Range);
    }

    [Fact] public void TwoTrailingSpaces() => Assert.Null(Before("hello fire  "));
    [Fact] public void NewlineBeforeCaret() => Assert.Null(Before("fire\n"));
    [Fact] public void MidSentenceCaret() => Assert.Equal("pizza", Before("I love pizza today", 12)?.Word);

    [Fact]
    public void EmojiBeforeWord()
    {
        var result = Before("🔥 fire")!;
        Assert.Equal("fire", result.Word);
        Assert.Equal(new TextSpan(3, 4), result.Range);
    }

    [Fact]
    public void PunctuationOnly()
    {
        foreach (var text in new[] { "!!!", "...", "" }) Assert.Null(Before(text));
    }

    [Fact]
    public void PunctuationAdjacentWord()
    {
        Assert.Equal("fire", Before("(fire)")?.Word);
        Assert.Equal("world", Before("hello, world")?.Word);
    }

    [Fact]
    public void RangeIsExactInsideSurroundingPunctuation()
    {
        var result = Before("(fire)")!;
        Assert.Equal(new TextSpan(1, 4), result.Range);
        Assert.Equal(")", result.Suffix);
    }

    [Fact] public void NumericToken() => Assert.Equal("100", Before("100")?.Word);

    [Fact]
    public void OutOfBoundsCaret()
    {
        Assert.Null(Before("hello", -1));
        Assert.Null(Before("hello", 999));
    }

    [Theory]
    [InlineData("fire", "fire")]
    [InlineData("fire ", "fire")]
    [InlineData("  \n", null)]
    [InlineData("hello pizza", "pizza")]
    [InlineData("!!!", null)]
    public void ExtractWordFromCopiedSnippet(string input, string? expected) =>
        Assert.Equal(expected, WordExtractor.ExtractWordFromCopiedSnippet(input));

    [Fact] public void CaretAtStartReturnsNil() => Assert.Null(Before("fire", 0));

    [Fact]
    public void WordIsReadBeforeCaretNotAfter()
    {
        var result = Before("fire pizza", 4)!;
        Assert.Equal("fire", result.Word);
        Assert.Equal(new TextSpan(0, 4), result.Range);
    }

    [Fact]
    public void InternalApostropheAndHyphenAreKept()
    {
        foreach (var word in new[] { "don't", "thumbs-up" })
        {
            var result = Before("so " + word)!;
            Assert.Equal(word, result.Word);
            Assert.Equal(new TextSpan(3, word.Length), result.Range);
        }
    }

    [Fact] public void EmojiOnlyTokenIsNotAWord() => Assert.Null(Before("hi ❤️"));

    [Fact]
    public void SingleTabCountsAsTrailingWhitespace()
    {
        var result = Before("fire\t")!;
        Assert.Equal("fire", result.Word);
        Assert.True(result.HasTrailingWhitespace);
    }

    [Fact] public void DecomposedAccentStaysInsideTheWord() => Assert.Equal(new TextSpan(0, 5), Before("cafe\u0301")!.Range);

    [Fact]
    public void SnippetKeepsTrailingPunctuationAsSuffix() =>
        Assert.Equal(new SnippetWord("fire", ". "), WordExtractor.ExtractLastWord("hello fire. "));

    [Fact]
    public void SnippetSkipsPunctuationOnlyTokens()
    {
        Assert.Equal("fire", WordExtractor.ExtractWordFromCopiedSnippet("fire !!!"));
        Assert.Null(WordExtractor.ExtractWordFromCopiedSnippet(""));
    }

    // InsertionPlanner

    [Fact]
    public void ReplacePlanOverwritesTheWord() =>
        Assert.Equal(new InsertionPlan(new TextSpan(6, 4), "🔥"), InsertionPlanner.Plan(Before("hello fire ")!, "🔥", InsertAction.Replace));

    [Fact]
    public void AppendPlanAddsLeadingSpaceOnlyWhenNeeded()
    {
        Assert.Equal(new InsertionPlan(new TextSpan(10, 0), " 🔥"), InsertionPlanner.Plan(Before("hello fire", 10)!, "🔥", InsertAction.Append));
        Assert.Equal(new InsertionPlan(new TextSpan(11, 0), "🔥"), InsertionPlanner.Plan(Before("hello fire ", 11)!, "🔥", InsertAction.Append));
    }

    [Fact]
    public void PlanWithoutWordInsertsAtCaret() =>
        Assert.Equal(new InsertionPlan(new TextSpan(7, 0), "🔥"), InsertionPlanner.Plan(ExtractedWord.Empty(7), "🔥", InsertAction.Replace));

    [Fact]
    public void KeystrokePlanReplaceReselectsSuffixAndTypesItBack() =>
        Assert.Equal(new KeystrokePlan(6, "🔥. "), InsertionPlanner.Keystrokes("fire", ". ", "🔥", InsertAction.Replace));

    [Fact]
    public void KeystrokePlanAppend()
    {
        Assert.Equal(new KeystrokePlan(0, " 🔥"), InsertionPlanner.Keystrokes("fire", "", "🔥", InsertAction.Append));
        Assert.Equal(new KeystrokePlan(0, "🔥"), InsertionPlanner.Keystrokes("fire", " ", "🔥", InsertAction.Append));
    }

    [Fact]
    public void KeystrokePlanWithoutWordJustTypes() =>
        Assert.Equal(new KeystrokePlan(0, "🔥"), InsertionPlanner.Keystrokes("", "", "🔥", InsertAction.Replace));

    [Fact]
    public void KeystrokePlanCountsUserPerceivedCharacters() =>
        Assert.Equal(new KeystrokePlan(5, "🔥"), InsertionPlanner.Keystrokes("cafe\u0301s", "", "🔥", InsertAction.Replace));

    // Cursor (word around the caret)

    [Fact]
    public void CaretAtStartMiddleAndEndOfWord()
    {
        for (var caret = 0; caret <= 5; caret++)
        {
            var found = Around("pizza", caret)!;
            Assert.Equal("pizza", found.Word);
            Assert.Equal(new TextSpan(0, 5), found.Range);
            Assert.Equal(caret, found.Caret);
        }
    }

    [Fact]
    public void PicksTheWordUnderTheCaretInASentence()
    {
        var text = "I want pizza now";
        var middle = Around(text, 10)!;
        Assert.Equal("pizza", middle.Word);
        Assert.Equal(new TextSpan(7, 5), middle.Range);
        Assert.Equal("pizza", Around(text, 7)!.Word);
        Assert.Equal("pizza", Around(text, 12)!.Word);
    }

    [Fact]
    public void CaretBetweenTwoWordsBelongsToBothSides()
    {
        Assert.Equal("pizza", Around("pizza cake", 5)!.Word);
        Assert.Equal("cake", Around("pizza cake", 6)!.Word);
    }

    [Fact]
    public void CaretInWhitespaceOnlyReturnsNil()
    {
        Assert.Null(Around("pizza  cake", 6));
        Assert.Null(Around("   ", 1));
        Assert.Null(Around("", 0));
    }

    [Fact]
    public void AroundOutOfBoundsReturnsNil()
    {
        Assert.Null(Around("pizza", -1));
        Assert.Null(Around("pizza", 6));
    }

    [Fact]
    public void AroundEmojiBeforeWord()
    {
        var found = Around("🍕pizza", 4)!;
        Assert.Equal("pizza", found.Word);
        Assert.Equal(new TextSpan(2, 5), found.Range);
    }

    [Fact]
    public void PunctuationIsNotPartOfTheWord()
    {
        var found = Around("(pizza!)", 3)!;
        Assert.Equal("pizza", found.Word);
        Assert.Equal(new TextSpan(1, 5), found.Range);
        Assert.Null(Around("(pizza!)", 8));
    }

    [Fact]
    public void AroundInternalApostropheAndHyphenStayInTheWord()
    {
        Assert.Equal("don't", Around("don't stop", 2)!.Word);
        Assert.Equal("thumbs-up", Around("a thumbs-up b", 6)!.Word);
    }

    [Fact]
    public void WordBeforeCaretIsUnchanged()
    {
        var found = Before("I want pizza ", 13)!;
        Assert.Equal("pizza", found.Word);
        Assert.True(found.HasTrailingWhitespace);
    }

    // Phrases

    [Fact]
    public void PrecedingPhraseFromMiddleOfSecondWord()
    {
        var text = "I love green heart";
        var word = Around(text, 16)!;
        var phrase = WordExtractor.ExtractPrecedingTwoWordPhrase(word, text)!;
        Assert.Equal("green heart", phrase.Word);
        Assert.Equal(new TextSpan(7, 11), phrase.Range);
        Assert.Equal(word.Caret, phrase.Caret);
        Assert.Equal(word.HasTrailingWhitespace, phrase.HasTrailingWhitespace);
        Assert.Equal(word.Suffix, phrase.Suffix);
    }

    [Fact]
    public void PrecedingPhraseCarriesTrailingSpaceInfoFromWord()
    {
        var text = "green heart ";
        var phrase = WordExtractor.ExtractPrecedingTwoWordPhrase(Before(text, 12)!, text)!;
        Assert.Equal("green heart", phrase.Word);
        Assert.Equal(new TextSpan(0, 11), phrase.Range);
        Assert.True(phrase.HasTrailingWhitespace);
        Assert.Equal(" ", phrase.Suffix);
    }

    [Fact]
    public void PrecedingPhraseAcceptsATab()
    {
        var text = "green\theart";
        Assert.Equal("green\theart", WordExtractor.ExtractPrecedingTwoWordPhrase(Around(text, 8)!, text)?.Word);
    }

    [Fact]
    public void NoPrecedingPhraseAcrossPunctuationDoubleSpaceOrNewline()
    {
        foreach (var text in new[] { "green, heart", "green  heart", "green\nheart", "green (heart", "heart" })
        {
            var word = Around(text, text.Length)!;
            Assert.Equal("heart", word.Word);
            Assert.Null(WordExtractor.ExtractPrecedingTwoWordPhrase(word, text));
        }
    }

    [Fact]
    public void FollowingPhraseFromFirstWord()
    {
        var text = "I love green heart please";
        var word = Around(text, 9)!;
        Assert.Equal("green", word.Word);
        var phrase = WordExtractor.ExtractFollowingTwoWordPhrase(word, text)!;
        Assert.Equal("green heart", phrase.Word);
        Assert.Equal(new TextSpan(7, 11), phrase.Range);
        Assert.Equal(9, phrase.Caret);
    }

    [Fact]
    public void NoFollowingPhraseAtEndOrAcrossPunctuation()
    {
        foreach (var text in new[] { "green", "green ", "green, heart", "green  heart", "green\nheart", "green (heart" })
            Assert.Null(WordExtractor.ExtractFollowingTwoWordPhrase(Around(text, 2)!, text));
    }

    [Fact]
    public void WholePhraseRangeIsReplacedByTheEmoji()
    {
        var text = "I love green heart!";
        var phrase = WordExtractor.ExtractFollowingTwoWordPhrase(Around(text, 9)!, text)!;
        Assert.Equal("I love 💚!", Apply(text, InsertionPlanner.Plan(phrase, "💚", InsertAction.Replace)));
    }

    [Fact]
    public void ClickInsideWordReplacesTheWholeWord()
    {
        var text = "I want pizza now";
        Assert.Equal("I want 🍕 now", Apply(text, InsertionPlanner.Plan(Around(text, 9)!, "🍕", InsertAction.Replace)));
    }

    // Cursor suggestions on the real catalog

    private static CursorSuggestion? Cursor(string text, int caret) => Catalog.Matcher.SuggestionsAroundCaret(text, caret);

    [Fact]
    public void ClickingEitherHalfOfAPhraseSuggestsIt()
    {
        var text = "I love green heart a lot";
        foreach (var caret in new[] { 7, 9, 12, 13, 15, 18 })
        {
            var found = Cursor(text, caret)!;
            Assert.Equal("green heart", found.Extracted.Word);
            Assert.Equal(new TextSpan(7, 11), found.Extracted.Range);
            Assert.Equal("💚", found.Matches[0].Entry.Emoji);
        }
    }

    [Fact]
    public void ClickingWordFallsBackFromNonPhraseToSingleWord()
    {
        var found = Cursor("I want pizza", 9)!;
        Assert.Equal("pizza", found.Extracted.Word);
        Assert.Equal(new TextSpan(7, 5), found.Extracted.Range);
        Assert.Equal("🍕", found.Matches[0].Entry.Emoji);
        Assert.Equal(12, found.Extracted.Caret);
    }

    [Fact]
    public void ClickingWordWithoutEmojiOffersNothing()
    {
        Assert.Null(Cursor("I want pizza", 3));
        Assert.Null(Cursor("zzzzz qqqqq", 2));
        Assert.Null(Cursor("   ", 1));
    }

    [Fact]
    public void ClickedWordReplacementKeepsSurroundingText()
    {
        var text = "I want pizza now";
        var found = Cursor(text, 8)!;
        Assert.Equal("I want 🍕 now", Apply(text, InsertionPlanner.Plan(found.Extracted, "🍕", InsertAction.Replace)));
        Assert.Equal("I want pizza 🍕 now", Apply(text, InsertionPlanner.Plan(found.Extracted, "🍕", InsertAction.Append)));
    }
}
