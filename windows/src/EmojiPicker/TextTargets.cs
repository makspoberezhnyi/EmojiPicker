using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using EmojiPicker.Core;
using static EmojiPicker.Native;

namespace EmojiPicker;

/// <summary>
/// Everything needed to put an emoji back where the user was typing.
///
/// Another app is always driven with keystrokes (Windows has no reliable way to edit a foreign field in place):
/// step <see cref="RightMoves"/> characters right to the end of the word, delete the word plus <see cref="Suffix"/>
/// with Backspace, then type the emoji (and the suffix again). A text box in our own window is edited directly.
/// </summary>
public sealed class CaptureContext
{
    /// <summary>Our own text box (the "Try it" field), edited directly.</summary>
    public TextBox? LocalBox { get; init; }
    /// <summary>For <see cref="LocalBox"/>: the exact range of the word.</summary>
    public ExtractedWord? LocalWord { get; init; }
    /// <summary>The window to type into (another app).</summary>
    public nint Hwnd { get; init; }

    /// <summary>The word or phrase that seeds the search and that Replace removes; empty in search mode.</summary>
    public string Word { get; init; } = "";
    /// <summary>Text between the end of <see cref="Word"/> and the caret (trailing punctuation, one space).</summary>
    public string Suffix { get; init; } = "";
    /// <summary>Characters between the caret and the end of the word (the caret rests inside a clicked word).</summary>
    public int RightMoves { get; init; }
    /// <summary>Where the bar is anchored, in physical screen pixels.</summary>
    public ScreenRect Anchor { get; init; }

    public bool HasTrailingSpace => Suffix.Length > 0 && WordExtractorExtensions.IsHorizontalSpace(Suffix[^1]);
    public bool IsLocal => LocalBox is not null;
    /// <summary>A bar opened for the word under the caret has an exact context the keystroke buffer knows nothing about.</summary>
    public bool FromCursor { get; init; }

    public CaptureContext WithWord(string word, string suffix) => new()
    {
        Hwnd = Hwnd,
        Word = word,
        Suffix = suffix,
        Anchor = Anchor,
    };
}

internal static class WordExtractorExtensions
{
    public static bool IsHorizontalSpace(char c) => char.IsWhiteSpace(c) && c is not ('\n' or '\r' or '\u0085' or '\u2028' or '\u2029' or '\v' or '\f');
}

/// <summary>The text of the focused field and where its caret is, read without touching anything.</summary>
public sealed class CaretText
{
    public required string Text { get; init; }
    public required int Caret { get; init; }
    /// <summary>Builds the insertion context for a word found in <see cref="Text"/>.</summary>
    public required Func<ExtractedWord, Task<CaptureContext>> MakeContext { get; init; }
}

/// <summary>
/// Finds the word the user is on and where the caret is, and puts emoji into the focused app: the Windows
/// counterpart of the macOS <c>AccessibilityController</c>. Nothing here selects or copies text except the explicit
/// Ctrl+Shift+E capture in fields that hide their text, which restores the clipboard afterwards.
/// </summary>
public sealed class TextTargets
{
    // MARK: Own window

    /// <summary>The focused text box of our own app, when our app is in front.</summary>
    public static TextBox? FocusedLocalBox()
    {
        if (!ForegroundInfo.Current().IsOwnProcess) return null;
        return Keyboard.FocusedElement is TextBox { IsReadOnly: false, IsEnabled: true } box ? box : null;
    }

    private static ScreenRect LocalRect(TextBox box, int index)
    {
        try
        {
            index = Math.Clamp(index, 0, box.Text.Length);
            var rect = box.GetRectFromCharacterIndex(index);
            if (rect.IsEmpty || double.IsInfinity(rect.Height)) throw new InvalidOperationException();
            var topLeft = box.PointToScreen(rect.TopLeft);
            var bottomRight = box.PointToScreen(rect.BottomRight);
            return new ScreenRect(topLeft.X, topLeft.Y, Math.Max(1, bottomRight.X - topLeft.X), bottomRight.Y - topLeft.Y);
        }
        catch
        {
            return ScreenRect.AroundMouse();
        }
    }

    private static CaptureContext LocalContext(TextBox box, ExtractedWord extracted) => new()
    {
        LocalBox = box,
        LocalWord = extracted,
        Word = extracted.Word,
        Suffix = extracted.Suffix,
        Anchor = LocalRect(box, extracted.Word.Length > 0 ? extracted.Range.Location : extracted.Caret),
    };

    private static ExtractedWord ExtractBeforeCaret(string text, int caret, bool asPhrase, EmojiMatcher? phraseMatcher = null)
    {
        if (WordExtractor.ExtractWordBeforeCaret(text, caret) is not { } word) return ExtractedWord.Empty(caret);
        var phrase = WordExtractor.ExtractPrecedingTwoWordPhrase(word, text);
        if (phrase is null) return word;
        if (asPhrase) return phrase;
        if (phraseMatcher is not null && phraseMatcher.LiveSuggestions(phrase.Word, limit: 1).Count > 0) return phrase;
        return word;
    }

    // MARK: Live (as-you-type)

    /// <summary>
    /// Where the live bar should go, and how to insert, for a word (or two-word phrase) known from the keystrokes.
    /// Never selects or copies anything. Returns null in password fields.
    /// </summary>
    public async Task<CaptureContext?> CaptureLiveAsync(string word, bool hasTrailingSpace, CancellationToken token)
    {
        var suffix = hasTrailingSpace ? " " : "";
        var isPhrase = word.Contains(' ');

        // 1. A text box in our own window: the key reaches it a moment after the hook saw it.
        if (FocusedLocalBox() is { } box)
        {
            for (var attempt = 0; attempt < 3; attempt++)
            {
                await Task.Delay(attempt == 0 ? 20 : 35, token);
                var extracted = ExtractBeforeCaret(box.Text, box.CaretIndex, isPhrase);
                if (string.Equals(extracted.Word, word, StringComparison.OrdinalIgnoreCase)
                    && extracted.HasTrailingWhitespace == hasTrailingSpace && extracted.Suffix == suffix)
                {
                    return LocalContext(box, extracted);
                }
            }
            return null;
        }

        var foreground = ForegroundInfo.Current();
        if (foreground.IsOwnProcess || foreground.Hwnd == 0) return null;
        if (FocusReader.IsWin32PasswordField(foreground)) return null;

        await Task.Delay(30, token);
        var field = await FocusReader.InspectAsync(readText: false, token: token);
        token.ThrowIfCancellationRequested();
        if (field?.IsPassword == true) return null;

        ScreenRect? anchor = null;
        if (field is not null)
        {
            // The word's own rectangle, so the bar lines up under it.
            var start = -(word.Length + suffix.Length);
            anchor = await FocusReader.RangeRectAsync(field, start, -suffix.Length);
        }
        anchor ??= FocusReader.SystemCaretRect(foreground) ?? field?.CaretRect ?? SmallElementRect(field) ?? ScreenRect.AroundMouse();

        return new CaptureContext { Hwnd = foreground.Hwnd, Word = word, Suffix = suffix, Anchor = anchor.Value };
    }

    private static ScreenRect? SmallElementRect(FieldInfo? field) =>
        field?.ElementRect is { Height: > 0 and <= 120 } rect ? rect : null;

    // MARK: Caret text (reconcile, click / arrow back onto a word)

    /// <summary>
    /// The text around the caret of the focused, editable field. Null when the field hides its text, is a password
    /// field, has a selection, or nothing editable is focused.
    /// </summary>
    public async Task<CaretText?> ReadCaretTextAsync(CancellationToken token = default)
    {
        if (ForegroundInfo.Current().IsOwnProcess)
        {
            if (FocusedLocalBox() is not { } box || box.SelectionLength > 0) return null;
            return new CaretText
            {
                Text = box.Text,
                Caret = box.CaretIndex,
                MakeContext = extracted => Task.FromResult(LocalContext(box, extracted)),
            };
        }

        var foreground = ForegroundInfo.Current();
        if (foreground.Hwnd == 0 || FocusReader.IsWin32PasswordField(foreground)) return null;
        var field = await FocusReader.InspectAsync(readText: true, token: token);
        if (field is null || field.IsPassword || !field.IsEditable || field.HasSelection || field.Text is null) return null;

        var text = field.Text;
        var caret = field.Caret;
        return new CaretText
        {
            Text = text,
            Caret = caret,
            MakeContext = async extracted =>
            {
                var range = extracted.Range;
                var rightMoves = caret < range.End ? TextUtil.GraphemeCount(text[caret..range.End]) : 0;
                var suffix = caret > range.End ? text[range.End..caret] : "";
                var anchor = await FocusReader.RangeRectAsync(field, range.Location - caret, range.End - caret)
                    ?? field.CaretRect ?? FocusReader.SystemCaretRect(foreground) ?? ScreenRect.AroundMouse();
                return new CaptureContext
                {
                    Hwnd = foreground.Hwnd,
                    Word = extracted.Word,
                    Suffix = suffix,
                    RightMoves = rightMoves,
                    Anchor = anchor,
                    FromCursor = true,
                };
            },
        };
    }

    // MARK: Explicit (Ctrl+Shift+E)

    /// <summary>
    /// Works out which word the user just typed and where the caret is. A two-word phrase that names an emoji is
    /// preferred over its last word. <paramref name="typedWord"/> is what the keystroke buffer saw (used when the
    /// field hides its text). Returns null only in password fields.
    /// </summary>
    public async Task<CaptureContext?> CaptureExplicitAsync(EmojiMatcher matcher, string? typedWord, bool typedTrailingSpace)
    {
        if (ForegroundInfo.Current().IsOwnProcess)
        {
            if (FocusedLocalBox() is { } box)
                return LocalContext(box, ExtractBeforeCaret(box.Text, box.CaretIndex, asPhrase: false, matcher));
            return new CaptureContext { Anchor = ScreenRect.AroundMouse() };
        }

        var foreground = ForegroundInfo.Current();
        if (FocusReader.IsWin32PasswordField(foreground)) return null;
        var field = await FocusReader.InspectAsync(readText: true, timeoutMs: 450);
        if (field?.IsPassword == true) return null;
        var caretAnchor = FocusReader.SystemCaretRect(foreground) ?? field?.CaretRect ?? SmallElementRect(field) ?? ScreenRect.AroundMouse();

        // 1. The field shows its text.
        if (field is { Text: { } text, HasSelection: false, IsEditable: true })
        {
            var extracted = ExtractBeforeCaret(text, field.Caret, asPhrase: false, matcher);
            ScreenRect? anchor = null;
            if (extracted.Word.Length > 0)
                anchor = await FocusReader.RangeRectAsync(field, extracted.Range.Location - field.Caret, extracted.Range.End - field.Caret);
            return new CaptureContext
            {
                Hwnd = foreground.Hwnd,
                Word = extracted.Word,
                Suffix = extracted.Suffix,
                Anchor = anchor ?? caretAnchor,
            };
        }

        // 2. We watched the word being typed.
        if (!string.IsNullOrEmpty(typedWord))
        {
            return new CaptureContext
            {
                Hwnd = foreground.Hwnd,
                Word = typedWord,
                Suffix = typedTrailingSpace ? " " : "",
                Anchor = caretAnchor,
            };
        }

        // 3. The field hides its text: read the word by selecting and copying it (never in terminals, where Ctrl+C interrupts).
        if (field?.HasSelection != true && !IsTerminal(foreground))
        {
            if (await CaptureViaClipboardAsync(matcher) is (var word, var suffix) && word.Length > 0)
                return new CaptureContext { Hwnd = foreground.Hwnd, Word = word, Suffix = suffix, Anchor = caretAnchor };
        }
        return new CaptureContext { Hwnd = foreground.Hwnd, Anchor = caretAnchor };
    }

    private static async Task<(string Word, string Suffix)?> CaptureViaClipboardAsync(EmojiMatcher matcher)
    {
        await InputSender.WaitForModifierRelease();
        var snapshot = ClipboardSnapshot.Take();
        var sequence = GetClipboardSequenceNumber();

        // Select the two words before the caret (a phrase like "green heart" may be there) and copy them.
        InputSender.Tap(VK_LEFT, 2, VK_CONTROL, VK_SHIFT);
        await Task.Delay(30);
        InputSender.Tap(VK_C, 1, VK_CONTROL);

        var copied = false;
        for (var i = 0; i < 15 && !copied; i++)
        {
            await Task.Delay(10);
            copied = GetClipboardSequenceNumber() != sequence;
        }
        string? snippet = null;
        if (copied)
        {
            try { snippet = Clipboard.GetText(); } catch { }
            // Collapse the selection back to its right edge, which is where the caret was.
            InputSender.Tap(VK_RIGHT);
            snapshot.Restore();
        }

        if (snippet is null || WordExtractor.ExtractLastWord(snippet) is not { } found || !IsSingleSpaceOrLess(found.Suffix)) return null;
        var extracted = ExtractBeforeCaret(snippet, snippet.Length, asPhrase: false, matcher);
        return extracted.Word.Length > 0 ? (extracted.Word, extracted.Suffix) : (found.Word, found.Suffix);
    }

    /// <summary>Mirrors WordExtractor: a newline, or two or more trailing spaces, mean "no current word".</summary>
    private static bool IsSingleSpaceOrLess(string suffix)
    {
        if (suffix.Any(c => c is '\n' or '\r')) return false;
        var trailing = suffix.Reverse().TakeWhile(char.IsWhiteSpace).Count();
        return trailing <= 1;
    }

    private static readonly string[] TerminalClasses = ["ConsoleWindowClass", "CASCADIA_HOSTING_WINDOW_CLASS", "mintty", "PuTTY", "VirtualConsoleClass"];
    private static readonly string[] TerminalProcesses = ["WindowsTerminal", "wezterm-gui", "alacritty", "Hyper", "Tabby", "kitty", "conhost", "cmd", "powershell", "pwsh", "mintty", "putty"];

    public static bool IsTerminal(ForegroundInfo foreground)
    {
        var className = GetClassName(foreground.Hwnd);
        if (TerminalClasses.Any(c => className.Equals(c, StringComparison.OrdinalIgnoreCase))) return true;
        try
        {
            using var process = Process.GetProcessById((int)foreground.ProcessId);
            return TerminalProcesses.Any(p => process.ProcessName.Equals(p, StringComparison.OrdinalIgnoreCase));
        }
        catch
        {
            return false;
        }
    }

    // MARK: Insertion

    /// <summary>Applies <paramref name="emoji"/> to the captured context. The bar must already be hidden.
    /// Returns false when the emoji could only be left on the clipboard.</summary>
    public async Task<bool> InsertAsync(string emoji, InsertAction action, CaptureContext context)
    {
        if (context.LocalBox is { } box)
        {
            InsertLocally(box, emoji, action, context.LocalWord ?? ExtractedWord.Empty(box.CaretIndex));
            return true;
        }

        if (context.Hwnd != 0 && GetForegroundWindow() != context.Hwnd)
        {
            SetForegroundWindow(context.Hwnd);
            for (var i = 0; i < 30 && GetForegroundWindow() != context.Hwnd; i++) await Task.Delay(10);
            if (GetForegroundWindow() != context.Hwnd)
            {
                ClipboardSnapshot.SetText(emoji);
                return false;
            }
            await Task.Delay(60);
        }

        await InputSender.WaitForModifierRelease();
        if (context.RightMoves > 0)
        {
            InputSender.Tap(VK_RIGHT, context.RightMoves);
            await Task.Delay(20);
        }
        var plan = InsertionPlanner.Keystrokes(context.Word, context.Suffix, emoji, action);
        if (plan.SelectBackCount > 0)
        {
            InputSender.Tap(VK_BACK, plan.SelectBackCount);
            // Let the app apply the deletions before the text arrives.
            await Task.Delay(25);
        }
        InputSender.Type(plan.Text);
        return true;
    }

    private static void InsertLocally(TextBox box, string emoji, InsertAction action, ExtractedWord extracted)
    {
        var plan = InsertionPlanner.Plan(extracted, emoji, action);
        if (plan.Range.End > box.Text.Length)
        {
            // The text changed under us; insert at the current caret instead.
            plan = new InsertionPlan(new TextSpan(box.CaretIndex, 0), emoji);
        }
        box.Select(plan.Range.Location, plan.Range.Length);
        box.SelectedText = plan.Text;
        box.Select(plan.Range.Location + plan.Text.Length, 0);
        box.Focus();
    }
}
