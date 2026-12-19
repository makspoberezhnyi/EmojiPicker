using EmojiPicker.Core;
using static EmojiPicker.Native;

namespace EmojiPicker;

/// <summary>
/// Drives the automatic as-you-type suggestions, and routes keys for the explicit Ctrl+Shift+E bar.
///
/// It owns the <see cref="InputHook"/> handler and a <see cref="LiveTypingBuffer"/> that follows the word being typed.
/// Everything the user types passes through untouched, except the few keys that belong to a visible bar: 1–9 and Esc
/// for the live bar; digits, letters, arrows, Enter, Tab, Backspace and Esc for the Ctrl+Shift+E bar (which never
/// takes the keyboard focus: its search field is fed from here).
/// </summary>
public sealed class LiveCoordinator
{
    private const int LiveLimit = 8;

    private readonly SuggestionPanel _panel;
    private readonly EmojiMatcher _matcher;
    private readonly UsageStore _usage;
    private readonly TextTargets _targets;
    private readonly Settings _settings;
    private readonly Func<bool> _isExplicitCaptureRunning;
    private readonly Action<CaptureContext?> _setContext;

    private readonly LiveTypingBuffer _buffer = new();
    /// <summary>The word (by serial) whose suggestions the user waved away with Esc.</summary>
    private int? _suppressedSerial;
    private CaptureContext? _liveContext;
    private CancellationTokenSource? _presentCts;
    /// <summary>A pending "look at the word under the cursor" check (after a click or an arrow key).</summary>
    private CancellationTokenSource? _cursorCts;
    /// <summary>A pending check of the text really in the field, after a pause in typing.</summary>
    private CancellationTokenSource? _reconcileCts;
    /// <summary>Whether the focused field has shown it really holds what was typed (some apps expose stale text).</summary>
    private bool _fieldMirrorsTyping;
    /// <summary><c>true</c> while the bar on screen was opened for the word under the cursor (its context is exact).</summary>
    private bool _isCursorBar;
    private bool _isInserting;
    /// <summary>Key whose auto-repeats we swallow after its first press was consumed (holding 1 must not leak digits).</summary>
    private int? _swallowedRepeatVk;

    public LiveCoordinator(
        SuggestionPanel panel,
        EmojiMatcher matcher,
        UsageStore usage,
        TextTargets targets,
        Settings settings,
        Func<bool> isExplicitCaptureRunning,
        Action<CaptureContext?> setContext)
    {
        _panel = panel;
        _matcher = matcher;
        _usage = usage;
        _targets = targets;
        _settings = settings;
        _isExplicitCaptureRunning = isExplicitCaptureRunning;
        _setContext = setContext;
    }

    private bool IsEnabled => _settings.LiveSuggestionsEnabled;
    private bool InteractiveShowing => _panel.IsShowing && _panel.Mode == SuggestionPanel.PresentationMode.Interactive;
    private bool PassiveShowing => _panel.IsShowing && _panel.Mode == SuggestionPanel.PresentationMode.Passive;

    /// <summary>Call when the setting changes or periodically: removes a live bar once suggestions are switched off.</summary>
    public void Refresh()
    {
        if (!IsEnabled && PassiveShowing) HideLive();
    }

    // MARK: Hooks for the app

    /// <summary>The word the keystrokes saw last (the phrase the live bar shows, when it is up), for Ctrl+Shift+E.</summary>
    public (string? Word, bool HasTrailingSpace) TypedWord()
    {
        if (PassiveShowing && !_isCursorBar && _panel.Model.Query.Length > 0) return (_panel.Model.Query, _buffer.HasTrailingSpace);
        return _buffer.IsEmpty ? (null, false) : (_buffer.Word, _buffer.HasTrailingSpace);
    }

    /// <summary>The explicit hot key is about to take over: drop everything the live bar was doing.</summary>
    public void WillBeginExplicitCapture()
    {
        _buffer.Reset();
        CancelPending();
        _isCursorBar = false;
        if (PassiveShowing) _panel.Dismiss();
    }

    /// <summary>An emoji was picked (from either bar): the typed word is gone, so forget it.</summary>
    public void DidCommit()
    {
        _buffer.Reset();
        CancelPending();
        _liveContext = null;
        _isCursorBar = false;
    }

    public void InsertionStarted() => _isInserting = true;

    public void InsertionFinished()
    {
        _isInserting = false;
        _buffer.Reset();
    }

    // MARK: Input

    public bool Handle(HookEvent e)
    {
        switch (e)
        {
            case HookEvent.Interrupted:
                ResetTracking();
                return false;

            case HookEvent.MouseDown(var x, var y):
                // A click on the bar itself belongs to the bar.
                if (_panel.ContainsScreenPoint(x, y)) return false;
                ResetTracking();
                // Clicking anywhere else puts the bar away.
                if (_panel.IsShowing) _panel.Dismiss();
                return false;

            case HookEvent.MouseUp(var x, var y):
                if (_panel.ContainsScreenPoint(x, y)) return false;
                if (!IsEnabled || _isInserting || _isExplicitCaptureRunning() || InteractiveShowing) return false;
                // Give the target app a moment to move its caret to where the click landed.
                ScheduleCursorCheck(60);
                return false;

            case HookEvent.Key(var key):
                if (key.IsRepeat && key.Vk == _swallowedRepeatVk) return true;
                _swallowedRepeatVk = null;
                if (_isInserting || _isExplicitCaptureRunning()) return false;
                // Ctrl+Shift+E belongs to the hot key; leave the tracked word alone for it.
                if (key.Vk == VK_E && key.Modifiers == (KeyModifiers.Control | KeyModifiers.Shift)) return false;

                var consumed = InteractiveShowing ? HandleInteractive(key) : HandleTyping(key);
                if (consumed) _swallowedRepeatVk = key.Vk;
                return consumed;
        }
        return false;
    }

    // MARK: Live (as-you-type) mode

    private bool HandleTyping(KeyInput key)
    {
        // Any key outranks a pending cursor check: either the caret is about to move again, or text changes.
        Cancel(ref _cursorCts);
        Cancel(ref _reconcileCts);

        // A dead key (´ then e) composes with the next key; it is not part of the word yet.
        if (key.IsDeadKey) return false;

        if (!IsEnabled)
        {
            if (!_buffer.IsEmpty) _buffer.Reset();
            if (PassiveShowing) HideLive();
            return false;
        }

        if (PassiveShowing)
        {
            // Esc: put the bar away and leave this word alone.
            if (key.Vk == VK_ESCAPE && key.Modifiers == KeyModifiers.None)
            {
                _suppressedSerial = _buffer.WordSerial;
                HideLive();
                return true;
            }
            // 1–9: pick, and keep the digit out of the text. Only while the caret still touches the word: after a
            // space the word is finished, so "push 1" types a 1. A bar opened on a clicked word has an exact context.
            if (key.QuickPickDigit is { } digit
                && ((_buffer.ContainsLetter && !_buffer.HasTrailingSpace) || _isCursorBar)
                && digit <= _panel.Model.Matches.Count)
            {
                EnsureContextMatchesBuffer();
                _panel.Model.Commit(digit - 1);
                return true;
            }
        }

        var input = Classify(key);
        _buffer.Apply(input);
        RefreshLive();

        // Keystrokes lose track of the word after a fix in the middle of it, a backspace into older text or an
        // autocorrection. Once typing pauses, compare with what the field really holds.
        switch (input)
        {
            case TypingInput.Text(var typed):
                ScheduleReconcile(typed);
                break;
            case TypingInput.Backspace:
                ScheduleReconcile(null);
                break;
            default:
                _fieldMirrorsTyping = false;
                break;
        }

        // Arrowing back onto a word brings its suggestions back, once the caret has settled.
        if (key.Vk is VK_LEFT or VK_RIGHT or VK_UP or VK_DOWN) ScheduleCursorCheck(180);
        return false;
    }

    private void RefreshLive()
    {
        // A space finishes the word: the bar goes away so digits and the next word type normally.
        if (!IsEnabled || _buffer.IsEmpty || !_buffer.ContainsLetter || _buffer.HasTrailingSpace
            || _buffer.WordSerial == _suppressedSerial || !UsesPlainKeyboardLayout())
        {
            HideLive();
            return;
        }
        if (CurrentTarget() is not { } target)
        {
            HideLive();
            return;
        }
        if (PassiveShowing) _panel.UpdatePassive(target.Text, target.Matches);
        ScheduleContextCapture(target.Text);
    }

    /// <summary>
    /// What the bar is about: the two-word phrase just typed (green heart) when it names an emoji, otherwise the
    /// last word alone, so "want pizza" quietly falls back to "pizza".
    /// </summary>
    private (string Text, List<EmojiMatch> Matches)? CurrentTarget()
    {
        var usage = _usage.Snapshot();
        var tone = _settings.SkinTone;
        if (_buffer.TwoWordPhrase is { } phrase)
        {
            var phraseMatches = _matcher.LiveSuggestions(phrase, usage, LiveLimit, skinTone: tone);
            if (phraseMatches.Count > 0) return (phrase, phraseMatches);
        }
        var matches = _matcher.LiveSuggestions(_buffer.Word, usage, LiveLimit, skinTone: tone);
        return matches.Count == 0 ? null : (_buffer.Word, matches);
    }

    /// <summary>Works out where the caret is, without touching the user's text or clipboard. A newer keystroke cancels it.</summary>
    private async void ScheduleContextCapture(string word)
    {
        var token = Renew(ref _presentCts);
        var hasTrailingSpace = _buffer.HasTrailingSpace;
        CaptureContext? context;
        try
        {
            context = await _targets.CaptureLiveAsync(word, hasTrailingSpace, token);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        if (token.IsCancellationRequested) return;

        // A password field, or nowhere to anchor: show nothing (and remove a bar that was already up).
        if (context is null)
        {
            HideLive();
            return;
        }
        if (InteractiveShowing || _isExplicitCaptureRunning()) return;
        if (CurrentTarget() is not { } target)
        {
            HideLive();
            return;
        }

        _isCursorBar = false;
        _liveContext = context;
        _setContext(context);
        if (PassiveShowing) _panel.UpdatePassive(target.Text, target.Matches);
        else _panel.PresentPassive(target.Text, target.Matches, context.Anchor, _settings.EnterAction);
    }

    /// <summary>The context was captured a keystroke or two ago; make sure it still describes the word being replaced.</summary>
    private void EnsureContextMatchesBuffer()
    {
        if (_liveContext is not { } context || _isCursorBar) return;
        var wanted = _panel.Model.Query;
        var wantedSpace = _buffer.HasTrailingSpace;
        if (string.Equals(context.Word, wanted, StringComparison.OrdinalIgnoreCase) && context.HasTrailingSpace == wantedSpace) return;

        CaptureContext refreshed;
        if (context.LocalBox is { } box)
        {
            var word = WordExtractor.ExtractWordBeforeCaret(box.Text, box.CaretIndex);
            var extracted = word is null
                ? ExtractedWord.Empty(box.CaretIndex)
                : wanted.Contains(' ') ? WordExtractor.ExtractPrecedingTwoWordPhrase(word, box.Text) ?? word : word;
            refreshed = new CaptureContext { LocalBox = box, LocalWord = extracted, Word = extracted.Word, Suffix = extracted.Suffix, Anchor = context.Anchor };
        }
        else
        {
            refreshed = context.WithWord(wanted, wantedSpace ? " " : "");
        }
        _liveContext = refreshed;
        _setContext(refreshed);
    }

    private void HideLive()
    {
        Cancel(ref _presentCts);
        _liveContext = null;
        _isCursorBar = false;
        if (PassiveShowing) _panel.Dismiss();
    }

    private void ResetTracking()
    {
        _buffer.Reset();
        _fieldMirrorsTyping = false;
        Cancel(ref _cursorCts);
        Cancel(ref _reconcileCts);
        HideLive();
    }

    private void CancelPending()
    {
        Cancel(ref _presentCts);
        Cancel(ref _cursorCts);
        Cancel(ref _reconcileCts);
    }

    private static void Cancel(ref CancellationTokenSource? cts)
    {
        cts?.Cancel();
        cts = null;
    }

    private static CancellationToken Renew(ref CancellationTokenSource? cts)
    {
        cts?.Cancel();
        cts = new CancellationTokenSource();
        return cts.Token;
    }

    // MARK: Reconcile (keystrokes vs. the real text)

    /// <summary><paramref name="typed"/> is the text of the keystroke that scheduled this (null for a backspace).</summary>
    private async void ScheduleReconcile(string? typed)
    {
        var token = Renew(ref _reconcileCts);
        try
        {
            await Task.Delay(140, token);
            await ReconcileWithCaret(typed, token);
        }
        catch (OperationCanceledException)
        {
        }
    }

    /// <summary>
    /// Reads the word the caret really touches and, when the keystroke buffer got it wrong, adopts it and offers its
    /// emoji. This is what makes fixing a typo work: piza → arrow back, add z → pizza shows 🍕.
    /// Fields that hide their text keep the keystroke-only behaviour.
    /// </summary>
    private async Task ReconcileWithCaret(string? typed, CancellationToken token)
    {
        if (!IsEnabled || _isInserting || _isExplicitCaptureRunning() || InteractiveShowing
            || _buffer.HasTrailingSpace || !UsesPlainKeyboardLayout()) return;
        var caretText = await _targets.ReadCaretTextAsync(token);
        token.ThrowIfCancellationRequested();
        if (caretText is null) return;

        // Only a field that visibly holds what was just typed is trusted over the keystrokes.
        if (typed is not null)
        {
            var before = caretText.Text[..Math.Min(caretText.Caret, caretText.Text.Length)];
            _fieldMirrorsTyping = before.EndsWith(typed, StringComparison.OrdinalIgnoreCase);
        }
        if (!_fieldMirrorsTyping) return;

        if (WordExtractor.ExtractWordAroundCaret(caretText.Text, caretText.Caret) is not { } word)
        {
            // The caret touches no word (punctuation, an empty field): whatever the buffer thought is stale.
            _buffer.Reset();
            HideLive();
            return;
        }

        var caretAtWordEnd = word.Range.End == caretText.Caret;
        // The keystrokes agree with the field: RefreshLive already shows the right thing.
        if (caretAtWordEnd && word.Word == _buffer.Word) return;
        // A field that lags behind the keystrokes still shows a prefix of the word.
        if (caretAtWordEnd && _buffer.Word.Length > word.Word.Length
            && _buffer.Word.StartsWith(word.Word, StringComparison.OrdinalIgnoreCase)) return;
        if (caretAtWordEnd) _buffer.Resync(word.Word);

        if (_buffer.WordSerial == _suppressedSerial
            || _matcher.SuggestionsAroundCaret(caretText.Text, caretText.Caret, _usage.Snapshot(), LiveLimit, skinTone: _settings.SkinTone) is not { } found)
        {
            HideLive();
            return;
        }
        var context = await caretText.MakeContext(found.Extracted);
        token.ThrowIfCancellationRequested();
        PresentCursorBar(context, found.Matches);
    }

    // MARK: Cursor (click / arrow back onto a word)

    private async void ScheduleCursorCheck(int delayMs)
    {
        var token = Renew(ref _cursorCts);
        try
        {
            await Task.Delay(delayMs, token);
            await PresentForCursor(token);
        }
        catch (OperationCanceledException)
        {
        }
    }

    /// <summary>
    /// Looks at the word under the caret (never touching the text or clipboard) and pops the bar up for it, so a word
    /// typed earlier and skipped can still be turned into an emoji.
    /// </summary>
    private async Task PresentForCursor(CancellationToken token)
    {
        if (!IsEnabled || _isInserting || _isExplicitCaptureRunning() || InteractiveShowing || !UsesPlainKeyboardLayout()) return;
        var caretText = await _targets.ReadCaretTextAsync(token);
        token.ThrowIfCancellationRequested();
        var found = caretText is null
            ? null
            : _matcher.SuggestionsAroundCaret(caretText.Text, caretText.Caret, _usage.Snapshot(), LiveLimit, skinTone: _settings.SkinTone);
        if (caretText is null || found is null)
        {
            // Nothing worth suggesting here (or a selection / password field): drop a bar left from elsewhere.
            HideLive();
            return;
        }
        var context = await caretText.MakeContext(found.Extracted);
        token.ThrowIfCancellationRequested();
        if (InteractiveShowing || _isExplicitCaptureRunning()) return;
        _buffer.Reset();
        _suppressedSerial = null;
        PresentCursorBar(context, found.Matches);
    }

    /// <summary>Shows the bar for a word read from the field itself; its context holds the word's exact position.</summary>
    private void PresentCursorBar(CaptureContext context, List<EmojiMatch> matches)
    {
        Cancel(ref _presentCts);
        _liveContext = context;
        _isCursorBar = true;
        _setContext(context);
        if (PassiveShowing) _panel.UpdatePassive(context.Word, matches);
        else _panel.PresentPassive(context.Word, matches, context.Anchor, _settings.EnterAction);
    }

    // MARK: Explicit (Ctrl+Shift+E) mode

    /// <summary>Handles keys while the Ctrl+Shift+E bar is up. The bar never owns the keyboard, so its search is typed here.</summary>
    private bool HandleInteractive(KeyInput key)
    {
        var model = _panel.Model;
        var opposite = key.Modifiers.HasFlag(KeyModifiers.Shift);

        // Shortcuts change the text under the bar (or move the caret): the bar is stale now.
        if (key.HasShortcutModifier)
        {
            _panel.Dismiss();
            return false;
        }

        switch (key.Vk)
        {
            case VK_ESCAPE:
                _panel.Dismiss();
                return true;
            case VK_RETURN:
                model.CommitSelected(opposite);
                return true;
            case VK_TAB:
                model.CommitSelected(opposite: true);
                return true;
            case VK_LEFT:
                model.MoveSelection(-1);
                return true;
            case VK_RIGHT:
                model.MoveSelection(1);
                return true;
        }

        if (key.IsDeadKey) return true;

        if (model.IsEditing)
        {
            if (key.Vk == VK_BACK)
            {
                var elements = TextUtil.Graphemes(model.Query).ToList();
                model.SetQuery(string.Concat(elements.Take(Math.Max(0, elements.Count - 1))));
                return true;
            }
            if (PrintableText(key) is { } text)
            {
                model.BeginEditing(appending: text);
                return true;
            }
        }
        else
        {
            if (key.QuickPickDigit is { } digit && digit <= model.Matches.Count)
            {
                model.Commit(digit - 1);
                return true;
            }
            // Any letter starts refining the search.
            if (PrintableText(key) is { } text && TextUtil.IsLetter(text))
            {
                model.BeginEditing(appending: text);
                return true;
            }
        }

        // Anything else changes the text under the bar (or moves the caret).
        _panel.Dismiss();
        return false;
    }

    // MARK: Key classification

    /// <summary>Maps a key press onto what it does to the word being typed.</summary>
    public static TypingInput Classify(KeyInput key)
    {
        // Shortcuts (Ctrl, Alt, Win) never extend a word; they usually move or change the text.
        if (key.HasShortcutModifier) return TypingInput.ResetKey;
        switch (key.Vk)
        {
            case VK_BACK:
                return TypingInput.BackspaceKey;
            case VK_DELETE or VK_RETURN or VK_TAB or VK_ESCAPE or VK_LEFT or VK_RIGHT or VK_UP or VK_DOWN
                or VK_HOME or VK_END or VK_PRIOR or VK_NEXT or VK_INSERT or VK_HELP:
                return TypingInput.ResetKey;
        }
        return PrintableText(key) is { } text ? new TypingInput.Text(text) : TypingInput.ResetKey;
    }

    /// <summary>The characters a key types, or null for function keys and control characters.</summary>
    private static string? PrintableText(KeyInput key)
    {
        if (key.Characters.Length == 0) return null;
        return key.Characters.All(c => c >= 0x20 && c != 0x7F) ? key.Characters : null;
    }

    /// <summary>
    /// Input methods (Japanese, Chinese, Korean…) use digits to choose candidates and compose with raw keys, so live
    /// suggestions stay out of their way.
    /// </summary>
    private static bool UsesPlainKeyboardLayout()
    {
        var thread = GetWindowThreadProcessId(GetForegroundWindow(), out _);
        var language = (int)(GetKeyboardLayout(thread) & 0xFFFF);
        var primary = language & 0x3FF;
        return primary is not (0x04 or 0x11 or 0x12); // Chinese, Japanese, Korean
    }
}
