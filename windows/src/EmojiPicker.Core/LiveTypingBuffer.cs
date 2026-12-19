using System.Text;

namespace EmojiPicker.Core;

/// <summary>One keystroke, already classified by the caller.</summary>
public abstract record TypingInput
{
    /// <summary>Printable characters produced by a key press (usually one).</summary>
    public sealed record Text(string Value) : TypingInput;
    public sealed record Backspace : TypingInput;
    /// <summary>Anything that ends the current word: Enter, Tab, Esc, arrows, Ctrl/Alt/Win shortcuts, clicks, app switches.</summary>
    public sealed record Reset : TypingInput;

    public static readonly TypingInput BackspaceKey = new Backspace();
    public static readonly TypingInput ResetKey = new Reset();
}

/// <summary>
/// Tracks the word the user is typing right now, from the keystrokes alone (no access to the text field).
/// The current word stays live for one trailing space, like an iPhone keyboard. A second space, any punctuation,
/// Enter/Tab/arrows, a shortcut or a mouse click all end the word.
/// </summary>
public sealed class LiveTypingBuffer
{
    /// <summary>The word being typed (original casing), without trailing spaces.</summary>
    public string Word { get; private set; } = "";
    /// <summary>The word typed just before <see cref="Word"/>, when exactly one space separated them.</summary>
    public string? PreviousWord { get; private set; }
    /// <summary>0 while the caret is right after the word, 1 after exactly one space.</summary>
    public int TrailingSpaceCount { get; private set; }
    /// <summary>Increments every time a new word starts (remembers "the user dismissed that word").</summary>
    public int WordSerial { get; private set; }

    public bool IsEmpty => Word.Length == 0;
    public bool HasTrailingSpace => TrailingSpaceCount > 0;

    /// <summary>"green heart" once two words were typed in a row; null while only one word exists.</summary>
    public string? TwoWordPhrase =>
        string.IsNullOrEmpty(PreviousWord) || Word.Length == 0 ? null : $"{PreviousWord} {Word}";

    /// <summary><c>true</c> when the word has a letter. Digit-only words are numbers, never hijacked by 1–9.</summary>
    public bool ContainsLetter => Word.EnumerateRunes().Any(Rune.IsLetter);

    public void Apply(TypingInput input)
    {
        switch (input)
        {
            case TypingInput.Reset:
                Reset();
                break;
            case TypingInput.Backspace:
                DoBackspace();
                break;
            case TypingInput.Text text:
                foreach (var element in TextUtil.Graphemes(text.Value)) ApplyCharacter(element);
                break;
        }
    }

    public void Reset()
    {
        Word = "";
        PreviousWord = null;
        TrailingSpaceCount = 0;
    }

    /// <summary>
    /// Replaces the tracked word with the word really in the text field (read back through UI Automation), so the
    /// next keystroke extends the real word instead of a fragment. The caret must sit right after the word.
    /// </summary>
    public void Resync(string newWord)
    {
        if (newWord == Word && TrailingSpaceCount == 0) return;
        if (!string.Equals(newWord, Word, StringComparison.OrdinalIgnoreCase)) WordSerial++;
        Word = newWord;
        PreviousWord = null;
        TrailingSpaceCount = 0;
    }

    private void ApplyCharacter(string element)
    {
        if (element is " " or "\u00A0")
        {
            Space();
        }
        else if (IsWordCharacter(element))
        {
            Append(element);
        }
        else if (element is "'" or "\u2019" or "-" && Word.Length > 0 && TrailingSpaceCount == 0)
        {
            // Internal apostrophe / hyphen (don't, thumbs-up).
            Word += element;
        }
        else
        {
            // Punctuation, symbols, newlines, control characters.
            Reset();
        }
    }

    private void Append(string element)
    {
        if (TrailingSpaceCount > 0 || Word.Length == 0)
        {
            // Crossing a single space keeps the finished word as the first half of a possible phrase.
            PreviousWord = TrailingSpaceCount > 0 && Word.Length > 0 ? Word : null;
            Word = "";
            TrailingSpaceCount = 0;
            WordSerial++;
        }
        Word += element;
    }

    private void Space()
    {
        if (Word.Length > 0 && TrailingSpaceCount == 0) TrailingSpaceCount = 1;
        else Reset();
    }

    private void DoBackspace()
    {
        if (TrailingSpaceCount > 0)
        {
            TrailingSpaceCount = 0;
        }
        else if (Word.Length > 0)
        {
            var elements = TextUtil.Graphemes(Word).ToList();
            Word = string.Concat(elements.Take(elements.Count - 1));
            if (Word.Length == 0 && PreviousWord is { } previous)
            {
                // "green h" ⌫ is "green " again: step back onto the first word.
                Word = previous;
                PreviousWord = null;
                TrailingSpaceCount = 1;
            }
        }
    }

    private static bool IsWordCharacter(string element) =>
        Rune.TryGetRuneAt(element, 0, out var rune) && (Rune.IsLetter(rune) || Rune.IsNumber(rune));
}
