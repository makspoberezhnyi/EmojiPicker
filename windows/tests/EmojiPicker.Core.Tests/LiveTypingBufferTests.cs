namespace EmojiPicker.Core.Tests;

public class LiveTypingBufferTests
{
    internal static LiveTypingBuffer Typed(string text)
    {
        var buffer = new LiveTypingBuffer();
        foreach (var element in TextUtil.Graphemes(text)) buffer.Apply(new TypingInput.Text(element));
        return buffer;
    }

    private static readonly TypingInput Backspace = TypingInput.BackspaceKey;
    private static readonly TypingInput Reset = TypingInput.ResetKey;

    [Fact]
    public void StartsEmpty()
    {
        var buffer = new LiveTypingBuffer();
        Assert.Equal("", buffer.Word);
        Assert.Equal(0, buffer.TrailingSpaceCount);
        Assert.True(buffer.IsEmpty);
    }

    [Fact]
    public void AccumulatesLettersIntoWord()
    {
        var buffer = Typed("pizza");
        Assert.Equal("pizza", buffer.Word);
        Assert.Equal(0, buffer.TrailingSpaceCount);
    }

    [Fact]
    public void MultiCharacterTextEventIsHandledPerCharacter()
    {
        var buffer = new LiveTypingBuffer();
        buffer.Apply(new TypingInput.Text("fire"));
        Assert.Equal("fire", buffer.Word);
    }

    [Fact]
    public void SingleTrailingSpaceKeepsWordAlive()
    {
        var buffer = Typed("fire ");
        Assert.Equal("fire", buffer.Word);
        Assert.Equal(1, buffer.TrailingSpaceCount);
        Assert.True(buffer.HasTrailingSpace);
    }

    [Fact]
    public void SecondSpaceClearsTheBuffer()
    {
        var buffer = Typed("fire  ");
        Assert.Equal("", buffer.Word);
        Assert.Equal(0, buffer.TrailingSpaceCount);
    }

    [Fact]
    public void TypingAfterTrailingSpaceStartsNewWord()
    {
        var buffer = Typed("fire pizza");
        Assert.Equal("pizza", buffer.Word);
        Assert.Equal(0, buffer.TrailingSpaceCount);
    }

    [Fact]
    public void LeadingSpaceDoesNothing()
    {
        var buffer = Typed(" ");
        Assert.True(buffer.IsEmpty);
        Assert.Equal(0, buffer.TrailingSpaceCount);
    }

    [Fact]
    public void BackspaceRemovesLastCharacter()
    {
        var buffer = Typed("pizzz");
        buffer.Apply(Backspace);
        Assert.Equal("pizz", buffer.Word);
        buffer.Apply(new TypingInput.Text("a"));
        Assert.Equal("pizza", buffer.Word);
    }

    [Fact]
    public void BackspaceOverTrailingSpaceRestoresWord()
    {
        var buffer = Typed("fire ");
        buffer.Apply(Backspace);
        Assert.Equal("fire", buffer.Word);
        Assert.Equal(0, buffer.TrailingSpaceCount);
    }

    [Fact]
    public void BackspaceOnEmptyBufferIsHarmless()
    {
        var buffer = new LiveTypingBuffer();
        buffer.Apply(Backspace);
        Assert.True(buffer.IsEmpty);
    }

    [Fact]
    public void BackspacingWholeWordEmptiesBuffer()
    {
        var buffer = Typed("ab");
        buffer.Apply(Backspace);
        buffer.Apply(Backspace);
        Assert.True(buffer.IsEmpty);
    }

    [Fact]
    public void PunctuationEndsTheWord()
    {
        foreach (var mark in new[] { ".", ",", "!", "?", ";", ":", "(", ")", "/", "\n" })
        {
            var buffer = Typed("fire");
            buffer.Apply(new TypingInput.Text(mark));
            Assert.True(buffer.IsEmpty, $"{mark} should reset the buffer");
        }
    }

    [Fact]
    public void InternalApostropheAndHyphenStayInWord()
    {
        Assert.Equal("don't", Typed("don't").Word);
        Assert.Equal("thumbs-up", Typed("thumbs-up").Word);
    }

    [Fact]
    public void LeadingApostropheOrHyphenIsNotAWord()
    {
        Assert.True(Typed("-").IsEmpty);
        Assert.True(Typed("'").IsEmpty);
    }

    [Fact]
    public void ResetInputsClearTheBuffer()
    {
        var buffer = Typed("pizza");
        buffer.Apply(Reset);
        Assert.True(buffer.IsEmpty);
        Assert.Equal(0, buffer.TrailingSpaceCount);

        buffer = Typed("pizza ");
        buffer.Apply(Reset);
        Assert.True(buffer.IsEmpty);
        Assert.Equal(0, buffer.TrailingSpaceCount);
    }

    [Fact]
    public void DigitsJoinTheWordButDigitOnlyWordsAreNotLetters()
    {
        var number = Typed("100");
        Assert.Equal("100", number.Word);
        Assert.False(number.ContainsLetter);
        var mixed = Typed("cat2");
        Assert.Equal("cat2", mixed.Word);
        Assert.True(mixed.ContainsLetter);
        Assert.True(Typed("fire").ContainsLetter);
    }

    [Fact]
    public void WordSerialAdvancesOnlyWhenANewWordStarts()
    {
        var buffer = new LiveTypingBuffer();
        buffer.Apply(new TypingInput.Text("fire"));
        var first = buffer.WordSerial;
        buffer.Apply(new TypingInput.Text("s"));
        Assert.Equal(first, buffer.WordSerial);
        buffer.Apply(new TypingInput.Text(" "));
        Assert.Equal(first, buffer.WordSerial);
        buffer.Apply(new TypingInput.Text("a"));
        Assert.True(buffer.WordSerial > first);
        var second = buffer.WordSerial;
        buffer.Apply(Reset);
        buffer.Apply(new TypingInput.Text("b"));
        Assert.True(buffer.WordSerial > second);
    }

    [Fact]
    public void SameLettersAfterResetAreANewWord()
    {
        var buffer = Typed("fire");
        var serial = buffer.WordSerial;
        buffer.Apply(Reset);
        buffer.Apply(new TypingInput.Text("fire"));
        Assert.NotEqual(serial, buffer.WordSerial);
    }

    [Fact]
    public void NonBreakingSpaceActsLikeSpace()
    {
        var buffer = Typed("fire\u00A0");
        Assert.Equal("fire", buffer.Word);
        Assert.Equal(1, buffer.TrailingSpaceCount);
    }

    [Fact]
    public void ResyncAdoptsTheRealWordSoTypingExtendsIt()
    {
        var buffer = new LiveTypingBuffer();
        buffer.Apply(Reset);
        buffer.Apply(new TypingInput.Text("z"));
        buffer.Resync("pizza");
        Assert.Equal("pizza", buffer.Word);
        buffer.Apply(new TypingInput.Text("s"));
        Assert.Equal("pizzas", buffer.Word);
        Assert.False(buffer.HasTrailingSpace);
    }

    [Fact]
    public void ResyncToADifferentWordStartsANewSerial()
    {
        var buffer = Typed("teh");
        var serial = buffer.WordSerial;
        buffer.Resync("the");
        Assert.NotEqual(serial, buffer.WordSerial);
        buffer.Resync("the");
        Assert.Equal("the", buffer.Word);
    }

    [Fact]
    public void ResyncDropsThePhraseHalf()
    {
        var buffer = Typed("green hart");
        Assert.Equal("green hart", buffer.TwoWordPhrase);
        buffer.Resync("heart");
        Assert.Null(buffer.TwoWordPhrase);
    }

    // Two-word phrases

    [Fact]
    public void SingleWordHasNoPhrase()
    {
        var buffer = Typed("green");
        Assert.Null(buffer.PreviousWord);
        Assert.Null(buffer.TwoWordPhrase);
    }

    [Fact]
    public void WordPlusSpaceStillHasNoPreviousWord()
    {
        var buffer = Typed("green ");
        Assert.Equal("green", buffer.Word);
        Assert.Equal(1, buffer.TrailingSpaceCount);
        Assert.Null(buffer.PreviousWord);
        Assert.Null(buffer.TwoWordPhrase);
    }

    [Fact]
    public void StartingSecondWordRemembersFirst()
    {
        var buffer = Typed("green h");
        Assert.Equal("green", buffer.PreviousWord);
        Assert.Equal("h", buffer.Word);
        Assert.Equal(0, buffer.TrailingSpaceCount);
    }

    [Fact]
    public void TwoWordPhrase()
    {
        var buffer = Typed("green heart");
        Assert.Equal("green", buffer.PreviousWord);
        Assert.Equal("heart", buffer.Word);
        Assert.Equal("green heart", buffer.TwoWordPhrase);
    }

    [Fact]
    public void PhraseSurvivesOneTrailingSpace()
    {
        var buffer = Typed("green heart ");
        Assert.Equal("green heart", buffer.TwoWordPhrase);
        Assert.True(buffer.HasTrailingSpace);
    }

    [Fact] public void PhraseSlidesAlongThreeWords() => Assert.Equal("love pizza", Typed("i love pizza").TwoWordPhrase);

    [Fact]
    public void DoubleSpaceClearsBothWords()
    {
        var buffer = Typed("green  ");
        Assert.Equal("", buffer.Word);
        Assert.Null(buffer.PreviousWord);
        Assert.Null(buffer.TwoWordPhrase);
        var after = Typed("green  heart");
        Assert.Null(after.PreviousWord);
        Assert.Null(after.TwoWordPhrase);
    }

    [Fact]
    public void PunctuationClearsBothWords()
    {
        var buffer = Typed("green heart");
        buffer.Apply(new TypingInput.Text("!"));
        Assert.Equal("", buffer.Word);
        Assert.Null(buffer.PreviousWord);
        Assert.Null(buffer.TwoWordPhrase);
        Assert.Null(Typed("green, heart").PreviousWord);
    }

    [Fact]
    public void ResetClearsBothWords()
    {
        var buffer = Typed("green heart");
        buffer.Apply(Reset);
        Assert.Equal("", buffer.Word);
        Assert.Null(buffer.PreviousWord);
        Assert.Null(buffer.TwoWordPhrase);
    }

    [Fact]
    public void BackspaceWithinSecondWordKeepsPhrase()
    {
        var buffer = Typed("green heart");
        buffer.Apply(Backspace);
        Assert.Equal("hear", buffer.Word);
        Assert.Equal("green hear", buffer.TwoWordPhrase);
    }

    [Fact]
    public void BackspaceAcrossSpaceBoundaryRestoresFirstWord()
    {
        var buffer = Typed("green h");
        buffer.Apply(Backspace);
        Assert.Equal("green", buffer.Word);
        Assert.Equal(1, buffer.TrailingSpaceCount);
        Assert.Null(buffer.PreviousWord);
        Assert.Null(buffer.TwoWordPhrase);
        buffer.Apply(new TypingInput.Text("h"));
        Assert.Equal("green h", buffer.TwoWordPhrase);
    }

    [Fact]
    public void BackspaceOverTrailingSpaceKeepsPhrase()
    {
        var buffer = Typed("green heart ");
        buffer.Apply(Backspace);
        Assert.Equal("green heart", buffer.TwoWordPhrase);
        Assert.False(buffer.HasTrailingSpace);
    }
}
