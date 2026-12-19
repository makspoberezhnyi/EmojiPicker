using System.Globalization;
using System.Text;

namespace EmojiPicker.Core;

/// <summary>How a picked emoji is applied to the word that was detected.</summary>
public enum InsertAction
{
    /// <summary>Swap the detected word for the emoji.</summary>
    Replace,
    /// <summary>Keep the word and add the emoji after it.</summary>
    Append,
}

public static class InsertActionExtensions
{
    public static InsertAction Opposite(this InsertAction action) =>
        action == InsertAction.Replace ? InsertAction.Append : InsertAction.Replace;
}

/// <summary>A UTF-16 range (location + length), the C# stand-in for <c>NSRange</c>.</summary>
public readonly record struct TextSpan(int Location, int Length)
{
    public int End => Location + Length;
    public override string ToString() => $"{{{Location}, {Length}}}";
}

public sealed record ExtractedWord(
    // The word, stripped of surrounding punctuation.
    string Word,
    // UTF-16 range of exactly <see cref="Word"/> inside the source text.
    TextSpan Range,
    // <c>true</c> when exactly one space/tab sits between the word (plus suffix punctuation) and the caret.
    bool HasTrailingWhitespace,
    int Caret,
    // Everything between the end of the word and the caret (trailing punctuation and the optional space).
    string Suffix = "")
{
    /// <summary>A "nothing detected" placeholder anchored at the caret, so callers can treat search mode uniformly.</summary>
    public static ExtractedWord Empty(int caret) =>
        new("", new TextSpan(Math.Max(0, caret), 0), false, Math.Max(0, caret), "");
}

/// <summary>The last word of a copied snippet plus whatever follows it.</summary>
public sealed record SnippetWord(string Word, string Suffix);

public static class WordExtractor
{
    /// <summary>
    /// Finds the word that ends at (or one space/tab before) the caret. Returns null when the caret is at the start,
    /// out of bounds, directly after a newline, after two or more whitespace characters, or when the preceding token
    /// has no word characters.
    /// </summary>
    public static ExtractedWord? ExtractWordBeforeCaret(string text, int caret)
    {
        var length = text.Length;
        if (caret <= 0 || caret > length) return null;

        var end = caret;
        var hasTrailingWhitespace = false;
        var lastUnit = text[end - 1];
        if (IsNewline(lastUnit)) return null;
        if (IsWhitespace(lastUnit))
        {
            // Exactly one horizontal space/tab is tolerated.
            hasTrailingWhitespace = true;
            end -= 1;
            if (end <= 0 || IsWhitespace(text[end - 1])) return null;
        }

        var start = end;
        while (start > 0 && !IsWhitespace(text[start - 1])) start--;

        if (LastWordRange(text, new TextSpan(start, end - start)) is not { } wordRange) return null;
        return new ExtractedWord(
            text.Substring(wordRange.Location, wordRange.Length),
            wordRange,
            hasTrailingWhitespace,
            caret,
            text.Substring(wordRange.End, caret - wordRange.End));
    }

    /// <summary>
    /// Finds the word the caret touches: at its start (|pizza), inside it (piz|za) or at its end (pizza|).
    /// The range always covers the whole word. Returns null when the caret is out of bounds, in whitespace on
    /// both sides, or only touches punctuation.
    /// </summary>
    public static ExtractedWord? ExtractWordAroundCaret(string text, int caret)
    {
        var length = text.Length;
        if (caret < 0 || caret > length || length == 0) return null;

        var left = caret;
        while (left > 0 && !IsWhitespace(text[left - 1])) left--;
        var right = caret;
        while (right < length && !IsWhitespace(text[right])) right++;
        if (right <= left) return null;

        foreach (var range in WordRanges(text, new TextSpan(left, right - left)))
        {
            if (range.Location <= caret && caret <= range.End)
                return new ExtractedWord(text.Substring(range.Location, range.Length), range, false, caret, "");
        }
        return null;
    }

    /// <summary>
    /// The two-word phrase that ends with <paramref name="word"/> (I love green hea|rt → green heart). The words must be
    /// separated by exactly one space or tab, with no punctuation in between.
    /// </summary>
    public static ExtractedWord? ExtractPrecedingTwoWordPhrase(ExtractedWord word, string text)
    {
        var length = text.Length;
        var start = word.Range.Location;
        if (word.Word.Length == 0 || start < 2 || word.Range.End > length
            || !IsHorizontalSpace(text[start - 1]) || IsWhitespace(text[start - 2])) return null;

        var tokenStart = start - 2;
        while (tokenStart > 0 && !IsWhitespace(text[tokenStart - 1])) tokenStart--;

        var token = new TextSpan(tokenStart, start - 1 - tokenStart);
        if (LastWordRange(text, token) is not { } previous || previous.End != start - 1) return null;

        var range = new TextSpan(previous.Location, word.Range.End - previous.Location);
        return word with { Word = text.Substring(range.Location, range.Length), Range = range };
    }

    /// <summary>The two-word phrase that starts with <paramref name="word"/> (gre|en heart → green heart).</summary>
    public static ExtractedWord? ExtractFollowingTwoWordPhrase(ExtractedWord word, string text)
    {
        var length = text.Length;
        var end = word.Range.End;
        if (word.Word.Length == 0 || end + 1 >= length
            || !IsHorizontalSpace(text[end]) || IsWhitespace(text[end + 1])) return null;

        var tokenEnd = end + 1;
        while (tokenEnd < length && !IsWhitespace(text[tokenEnd])) tokenEnd++;

        var token = new TextSpan(end + 1, tokenEnd - end - 1);
        var next = WordRanges(text, token).FirstOrDefault(new TextSpan(-1, 0));
        if (next.Location != end + 1) return null;

        var range = new TextSpan(word.Range.Location, next.End - word.Range.Location);
        return new ExtractedWord(text.Substring(range.Location, range.Length), range, false, word.Caret, "");
    }

    /// <summary>The last valid word of a copied snippet (hello pizza → pizza).</summary>
    public static string? ExtractWordFromCopiedSnippet(string snippet) => ExtractLastWord(snippet)?.Word;

    /// <summary>Like <see cref="ExtractWordFromCopiedSnippet"/>, but also reports the text following the word.</summary>
    public static SnippetWord? ExtractLastWord(string snippet)
    {
        var end = snippet.Length;
        while (end > 0)
        {
            while (end > 0 && IsWhitespace(snippet[end - 1])) end--;
            if (end <= 0) return null;

            var start = end;
            while (start > 0 && !IsWhitespace(snippet[start - 1])) start--;

            if (LastWordRange(snippet, new TextSpan(start, end - start)) is { } wordRange)
                return new SnippetWord(snippet.Substring(wordRange.Location, wordRange.Length), snippet[wordRange.End..]);
            end = start;
        }
        return null;
    }

    // MARK: Internals

    internal static bool IsWhitespace(char unit) => char.IsWhiteSpace(unit);

    internal static bool IsNewline(char unit) =>
        unit is >= '\u000A' and <= '\u000D' or '\u0085' or '\u2028' or '\u2029';

    /// <summary>A space or tab (anything whitespace that does not break the line).</summary>
    internal static bool IsHorizontalSpace(char unit) => IsWhitespace(unit) && !IsNewline(unit);

    private enum ScalarKind { LetterOrNumber, Mark, Joiner, Other }

    private static ScalarKind KindOf(Rune rune)
    {
        switch (rune.Value)
        {
            case 0x27 or 0x2019 or 0x2D or 0x2010 or 0x2011:
                return ScalarKind.Joiner;
            case >= 0xFE00 and <= 0xFE0F or >= 0xE0100 and <= 0xE01EF or 0x20E3 or 0x200D:
                return ScalarKind.Other; // variation selectors, keycap enclosure, ZWJ belong to emoji, not words
        }
        return Rune.GetUnicodeCategory(rune) switch
        {
            UnicodeCategory.UppercaseLetter or UnicodeCategory.LowercaseLetter or UnicodeCategory.TitlecaseLetter
                or UnicodeCategory.ModifierLetter or UnicodeCategory.OtherLetter or UnicodeCategory.DecimalDigitNumber
                or UnicodeCategory.LetterNumber or UnicodeCategory.OtherNumber => ScalarKind.LetterOrNumber,
            UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark
                => ScalarKind.Mark,
            _ => ScalarKind.Other,
        };
    }

    private readonly record struct Item(ScalarKind Kind, int Offset, int Length);

    private static List<Item> Items(string text, TextSpan token)
    {
        var items = new List<Item>();
        var offset = token.Location;
        var end = token.End;
        while (offset < end)
        {
            if (Rune.DecodeFromUtf16(text.AsSpan(offset, end - offset), out var rune, out var consumed) != System.Buffers.OperationStatus.Done)
            {
                // A lone surrogate: treat it as one non-word unit.
                items.Add(new Item(ScalarKind.Other, offset, 1));
                offset += 1;
                continue;
            }
            items.Add(new Item(KindOf(rune), offset, consumed));
            offset += consumed;
        }
        return items;
    }

    /// <summary>Every word inside a whitespace-free token, in order, with exact UTF-16 ranges.</summary>
    private static List<TextSpan> WordRanges(string text, TextSpan token)
    {
        var ranges = new List<TextSpan>();
        if (token.Length <= 0) return ranges;
        var items = Items(text, token);
        var index = 0;
        while (index < items.Count)
        {
            if (items[index].Kind != ScalarKind.LetterOrNumber)
            {
                index++;
                continue;
            }
            var last = index;
            while (last + 1 < items.Count)
            {
                var next = items[last + 1];
                if (next.Kind is ScalarKind.LetterOrNumber or ScalarKind.Mark) last++;
                else if (next.Kind == ScalarKind.Joiner && last + 2 < items.Count && items[last + 2].Kind == ScalarKind.LetterOrNumber) last += 2;
                else break;
            }
            var start = items[index].Offset;
            ranges.Add(new TextSpan(start, items[last].Offset + items[last].Length - start));
            index = last + 1;
        }
        return ranges;
    }

    /// <summary>
    /// The last word inside a whitespace-free token: a run of letters/digits (plus combining marks), allowing a single
    /// internal apostrophe or hyphen (don't, thumbs-up). Surrounding punctuation and symbols are excluded.
    /// </summary>
    private static TextSpan? LastWordRange(string text, TextSpan token)
    {
        if (token.Length <= 0) return null;
        var items = Items(text, token);
        static bool IsWord(Item item) => item.Kind is ScalarKind.LetterOrNumber or ScalarKind.Mark;

        var anchor = items.FindLastIndex(i => i.Kind == ScalarKind.LetterOrNumber);
        if (anchor < 0) return null;

        // Marks directly after the anchor (decomposed accents) are part of the word.
        var last = anchor;
        while (last + 1 < items.Count && items[last + 1].Kind == ScalarKind.Mark) last++;

        var first = anchor;
        while (first > 0)
        {
            var previous = items[first - 1];
            if (IsWord(previous)) first--;
            else if (previous.Kind == ScalarKind.Joiner && first >= 2 && IsWord(items[first - 2])) first -= 2;
            else break;
        }

        var startOffset = items[first].Offset;
        return new TextSpan(startOffset, items[last].Offset + items[last].Length - startOffset);
    }
}

// MARK: - Insertion planning

/// <summary>Range (UTF-16, in the original text) to overwrite, and the text to put there.</summary>
public sealed record InsertionPlan(TextSpan Range, string Text);

/// <summary>How to apply an emoji with keystrokes only: delete this many characters before the caret, then type.</summary>
public sealed record KeystrokePlan(int SelectBackCount, string Text);

public static class InsertionPlanner
{
    /// <summary>
    /// Replace: the word's range becomes the emoji. Append: a zero-length edit at the caret, with a leading space
    /// unless one already precedes the caret. No detected word: the emoji is simply inserted at the caret.
    /// </summary>
    public static InsertionPlan Plan(ExtractedWord extracted, string emoji, InsertAction action)
    {
        if (extracted.Word.Length == 0) return new InsertionPlan(new TextSpan(extracted.Caret, 0), emoji);
        return action switch
        {
            InsertAction.Replace => new InsertionPlan(extracted.Range, emoji),
            _ => new InsertionPlan(new TextSpan(extracted.Caret, 0), extracted.HasTrailingWhitespace ? emoji : " " + emoji),
        };
    }

    /// <summary>
    /// Replace: remove the word and whatever followed it up to the caret, then type emoji + suffix, so trailing
    /// punctuation and spacing survive. Append: type at the caret, with a leading space unless one precedes it.
    /// Counts are user-perceived characters (one Shift+Left or Backspace each).
    /// </summary>
    public static KeystrokePlan Keystrokes(string word, string suffix, string emoji, InsertAction action)
    {
        if (word.Length == 0) return new KeystrokePlan(0, emoji);
        if (action == InsertAction.Replace)
            return new KeystrokePlan(TextUtil.GraphemeCount(word) + TextUtil.GraphemeCount(suffix), emoji + suffix);
        var lastChar = suffix.Length > 0 ? suffix[^1] : '\0';
        var endsWithSpace = suffix.Length > 0 && WordExtractor.IsHorizontalSpace(lastChar);
        return new KeystrokePlan(0, endsWithSpace ? emoji : " " + emoji);
    }
}

/// <summary>What the cursor is resting on: the text to replace and the emoji it can become.</summary>
public sealed record CursorSuggestion(ExtractedWord Extracted, List<EmojiMatch> Matches);

public static class CursorSuggestions
{
    /// <summary>
    /// Suggestions for the word the caret touches (start, middle or end), as when the user clicks back onto a word.
    /// Two-word phrases are tried first; if neither neighbouring phrase names an emoji, the single word is used.
    /// The returned word's caret is moved to the end of the replaced text, so Append lands right after it.
    /// </summary>
    public static CursorSuggestion? SuggestionsAroundCaret(
        this EmojiMatcher matcher,
        string text,
        int caret,
        UsageSnapshot? usage = null,
        int limit = 8,
        DateTimeOffset? now = null,
        SkinTone skinTone = SkinTone.None)
    {
        if (WordExtractor.ExtractWordAroundCaret(text, caret) is not { } word) return null;

        ExtractedWord?[] candidates =
        [
            WordExtractor.ExtractPrecedingTwoWordPhrase(word, text),
            WordExtractor.ExtractFollowingTwoWordPhrase(word, text),
            word,
        ];
        foreach (var candidate in candidates)
        {
            if (candidate is null) continue;
            var matches = matcher.LiveSuggestions(candidate.Word, usage, limit, now, skinTone);
            if (matches.Count == 0) continue;
            var anchored = new ExtractedWord(candidate.Word, candidate.Range, false, candidate.Range.End, "");
            return new CursorSuggestion(anchored, matches);
        }
        return null;
    }
}
