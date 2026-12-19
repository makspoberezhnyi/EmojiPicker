import AppKit
import Carbon.HIToolbox
import EmojiPickerCore

/// Drives the automatic as-you-type suggestions, and routes keys for the explicit ⌃⇧E bar.
///
/// It owns the `LiveTypingMonitor` (global event tap + local fallback) and a `LiveTypingBuffer` that follows the
/// word being typed. Everything the user types passes through untouched, except the few keys that belong to a
/// visible bar: `1`–`9` and `Esc` for the live bar; digits, arrows, Return, Tab and Esc for the ⌃⇧E bar.
@MainActor
final class LiveSuggestCoordinator {
    static let defaultsKey = "liveSuggestionsEnabled"
    private static let liveLimit = 8

    /// Defaults to on until the user flips the switch.
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    private let panel: SuggestionPanel
    private let matcher: EmojiMatcher
    private let usageStore: UsageStore
    private let accessibility: AccessibilityController
    private let monitor = LiveTypingMonitor()
    private let defaultAction: () -> InsertAction
    private let skinTone: () -> SkinTone
    private let isExplicitCaptureRunning: () -> Bool
    private let setContext: (CaptureContext?) -> Void

    private var buffer = LiveTypingBuffer()
    /// The word (by serial) whose suggestions the user waved away with Esc.
    private var suppressedSerial: Int?
    private var liveContext: CaptureContext?
    private var presentTask: Task<Void, Never>?
    /// A pending "look at the word under the cursor" check (after a click or an arrow key).
    private var cursorTask: Task<Void, Never>?
    /// A pending check of the text really in the field, after a pause in typing (see `reconcileWithCaret`).
    private var reconcileTask: Task<Void, Never>?
    /// Whether the focused field has shown it really holds what was typed. Google Docs, terminals and some
    /// Electron editors expose an empty or unrelated stand-in, which must never override the keystrokes.
    private var fieldMirrorsTyping = false
    /// `true` while the bar on screen was opened by `captureAtCursor`: its context holds the exact range of the
    /// word under the cursor, which the keystroke buffer knows nothing about and must never overwrite.
    private var isCursorBar = false
    private var isInserting = false
    /// Key whose auto-repeats we swallow after its first press was consumed (holding `1` must not leak digits).
    private var swallowedRepeatKeyCode: Int?

    var isTapActive: Bool { monitor.isTapActive }

    init(
        panel: SuggestionPanel,
        matcher: EmojiMatcher,
        usageStore: UsageStore,
        accessibility: AccessibilityController,
        defaultAction: @escaping () -> InsertAction,
        skinTone: @escaping () -> SkinTone = { .none },
        isExplicitCaptureRunning: @escaping () -> Bool,
        setContext: @escaping (CaptureContext?) -> Void
    ) {
        self.panel = panel
        self.matcher = matcher
        self.usageStore = usageStore
        self.accessibility = accessibility
        self.defaultAction = defaultAction
        self.skinTone = skinTone
        self.isExplicitCaptureRunning = isExplicitCaptureRunning
        self.setContext = setContext
        monitor.handler = { [weak self] input in self?.handle(input) ?? false }
    }

    func start() { monitor.start() }

    func stop() {
        cancelPending()
        monitor.stop()
    }

    /// Call periodically: starts the tap once Accessibility access has been granted, and revives a dead one.
    func refreshTap() {
        monitor.refresh()
        if !Self.isEnabled, panel.isShowing, panel.mode == .passive { hideLive() }
    }

    // MARK: Hooks for the app delegate

    /// The explicit hot key is about to take over: drop everything the live bar was doing.
    func willBeginExplicitCapture() {
        buffer.reset()
        cancelPending()
        isCursorBar = false
        if panel.isShowing, panel.mode == .passive { panel.dismiss() }
    }

    /// An emoji was picked (from either bar): the typed word is gone, so forget it.
    func didCommit() {
        buffer.reset()
        cancelPending()
        liveContext = nil
        isCursorBar = false
    }

    func insertionStarted() { isInserting = true }

    func insertionFinished() {
        isInserting = false
        buffer.reset()
    }

    // MARK: Input

    private func handle(_ input: LiveInput) -> Bool {
        switch input {
        case .interrupted:
            resetTracking()
            return false

        case let .mouseDown(point):
            // A click on the bar itself belongs to the bar.
            if panel.containsScreenPoint(point) { return false }
            resetTracking()
            return false

        case let .mouseUp(point):
            // A click on the bar itself (picking a tile) is not a move to another word.
            if panel.containsScreenPoint(point) { return false }
            guard Self.isEnabled, !isInserting, !isExplicitCaptureRunning(),
                  !(panel.isShowing && panel.mode == .interactive),
                  !IsSecureEventInputEnabled() else { return false }
            // Give the target app a moment to move its caret to where the click landed.
            scheduleCursorCheck(after: .milliseconds(60))
            return false

        case let .key(key):
            if key.isAutorepeat, key.keyCode == swallowedRepeatKeyCode { return true }
            swallowedRepeatKeyCode = nil
            guard !isInserting, !isExplicitCaptureRunning() else { return false }

            let consumed = (panel.isShowing && panel.mode == .interactive)
                ? handleInteractive(key)
                : handleTyping(key)
            if consumed { swallowedRepeatKeyCode = key.keyCode }
            return consumed
        }
    }

    // MARK: Live (as-you-type) mode

    private func handleTyping(_ key: LiveKeyInput) -> Bool {
        // Any key outranks a pending cursor check: either the caret is about to move again, or text changes.
        cursorTask?.cancel()
        cursorTask = nil
        reconcileTask?.cancel()
        reconcileTask = nil

        guard Self.isEnabled else {
            if !buffer.isEmpty { buffer.reset() }
            if panel.isShowing, panel.mode == .passive { hideLive() }
            return false
        }

        if panel.isShowing, panel.mode == .passive {
            // Esc: put the bar away and leave this word alone.
            if key.keyCode == kVK_Escape, key.modifiers.isEmpty {
                suppressedSerial = buffer.wordSerial
                hideLive()
                return true
            }
            // 1–9: pick, and keep the digit out of the text. Only while the caret is still touching the word:
            // after a space the word is finished, so `push 1` types a 1.
            // A bar opened by clicking onto a word has no typed buffer; its own context is already exact.
            if let digit = key.quickPickDigit,
               (buffer.containsLetter && !buffer.hasTrailingSpace) || isCursorBar,
               digit <= panel.model.matches.count {
                ensureContextMatchesBuffer()
                panel.model.commit(index: digit - 1)
                return true
            }
        }

        let input = Self.classify(key)
        buffer.apply(input)
        refresh()

        // Keystrokes lose track of the word after a fix in the middle of it, a backspace into older text or an
        // autocorrection. Once typing pauses, compare with what the field really holds.
        switch input {
        case let .text(typed):
            scheduleReconcile(typed: typed)
        case .backspace:
            scheduleReconcile(typed: nil)
        case .reset:
            fieldMirrorsTyping = false
        }

        // Arrowing back onto a word brings its suggestions back, once the caret has settled.
        if Self.isArrow(key) {
            scheduleCursorCheck(after: .milliseconds(180))
        }
        return false
    }

    private static func isArrow(_ key: LiveKeyInput) -> Bool {
        [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(key.keyCode)
    }

    private func refresh() {
        // A space finishes the word: the bar goes away so digits and the next word type normally.
        guard Self.isEnabled, !buffer.isEmpty, buffer.containsLetter, !buffer.hasTrailingSpace,
              buffer.wordSerial != suppressedSerial,
              !IsSecureEventInputEnabled(),
              Self.usesPlainKeyboardLayout() else {
            hideLive()
            return
        }

        guard let target = currentTarget() else {
            hideLive()
            return
        }

        if panel.isShowing, panel.mode == .passive {
            panel.updatePassive(word: target.text, matches: target.matches)
        }
        scheduleContextCapture(for: target.text)
    }

    /// What the bar is about: the two-word phrase just typed (`green heart`) when it names an emoji, otherwise
    /// the last word alone, so `want pizza` quietly falls back to `pizza`.
    private struct LiveTarget {
        let text: String
        let matches: [EmojiMatch]
    }

    private func currentTarget() -> LiveTarget? {
        let usage = usageStore.snapshot()
        let tone = skinTone()
        if let phrase = buffer.twoWordPhrase {
            let matches = matcher.liveSuggestions(for: phrase, usage: usage, limit: Self.liveLimit, skinTone: tone)
            if !matches.isEmpty { return LiveTarget(text: phrase, matches: matches) }
        }
        let matches = matcher.liveSuggestions(for: buffer.word, usage: usage, limit: Self.liveLimit, skinTone: tone)
        return matches.isEmpty ? nil : LiveTarget(text: buffer.word, matches: matches)
    }

    /// Works out where the caret is and how to insert, without ever touching the user's text or clipboard.
    /// A newer keystroke cancels it, so only the latest word is ever presented.
    private func scheduleContextCapture(for word: String) {
        presentTask?.cancel()
        let hasTrailingSpace = buffer.hasTrailingSpace

        presentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let context = await accessibility.captureLive(
                word: word,
                hasTrailingSpace: hasTrailingSpace,
                excluding: panel
            )
            guard !Task.isCancelled else { return }

            // A password field, or nowhere to anchor: show nothing (and remove a bar that was already up).
            guard let context else {
                hideLive()
                return
            }
            guard !(panel.isShowing && panel.mode == .interactive), !isExplicitCaptureRunning() else { return }

            guard let target = currentTarget() else {
                hideLive()
                return
            }

            isCursorBar = false
            liveContext = context
            setContext(context)
            if panel.isShowing, panel.mode == .passive {
                panel.updatePassive(word: target.text, matches: target.matches)
            } else {
                panel.presentPassive(
                    word: target.text,
                    matches: target.matches,
                    anchor: context.caretScreenRect,
                    defaultAction: defaultAction()
                )
            }
        }
    }

    /// The context was captured a keystroke or two ago; make sure it still describes the word being replaced.
    private func ensureContextMatchesBuffer() {
        // A context found under the cursor is exact already, and the buffer has nothing to compare it with.
        guard let context = liveContext, !isCursorBar else { return }
        let wantedWord = panel.model.query // what the bar shows: the word or two-word phrase
        let wanted = buffer.hasTrailingSpace

        let (app, hasTrailingSpace): (NSRunningApplication?, Bool) = switch context.source {
        case let .localTextView(_, extracted): (nil, extracted.hasTrailingWhitespace)
        case let .accessibility(app, _, extracted): (app, extracted.hasTrailingWhitespace)
        case let .clipboardFallback(app, _, hasTrailingSpace, _): (app, hasTrailingSpace)
        case let .none(app): (app, false)
        }
        let agrees = context.detectedWord.caseInsensitiveCompare(wantedWord) == .orderedSame
            && hasTrailingSpace == wanted
        guard !agrees else { return }

        let refreshed: CaptureContext
        if case let .localTextView(textView, _) = context.source {
            refreshed = accessibility.captureLocal(textView, asPhrase: wantedWord.contains(" "))
        } else {
            refreshed = CaptureContext(
                source: .clipboardFallback(
                    app: app,
                    word: wantedWord,
                    hasTrailingSpace: wanted,
                    suffix: wanted ? " " : ""
                ),
                detectedWord: wantedWord,
                caretScreenRect: context.caretScreenRect
            )
        }
        liveContext = refreshed
        setContext(refreshed)
    }

    private func hideLive() {
        presentTask?.cancel()
        presentTask = nil
        liveContext = nil
        isCursorBar = false
        if panel.isShowing, panel.mode == .passive { panel.dismiss() }
    }

    private func resetTracking() {
        buffer.reset()
        fieldMirrorsTyping = false
        cursorTask?.cancel()
        cursorTask = nil
        reconcileTask?.cancel()
        reconcileTask = nil
        hideLive()
    }

    private func cancelPending() {
        presentTask?.cancel()
        presentTask = nil
        cursorTask?.cancel()
        cursorTask = nil
        reconcileTask?.cancel()
        reconcileTask = nil
    }

    // MARK: Reconcile (keystrokes vs. the real text)

    /// `typed` is the text of the keystroke that scheduled this (nil for a backspace).
    private func scheduleReconcile(typed: String?) {
        reconcileTask?.cancel()
        reconcileTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard let self, !Task.isCancelled else { return }
            self.reconcileTask = nil
            self.reconcileWithCaret(typed: typed)
        }
    }

    /// Reads the word the caret really touches and, when the keystroke buffer got it wrong, adopts it and
    /// offers its emoji. This is what makes fixing a typo work: `piza` → arrow back, add `z` → `pizza` shows 🍕,
    /// without retyping the whole word. Fields that hide their text keep the keystroke-only behaviour.
    private func reconcileWithCaret(typed: String?) {
        guard Self.isEnabled, !isInserting, !isExplicitCaptureRunning(),
              !(panel.isShowing && panel.mode == .interactive),
              !buffer.hasTrailingSpace,
              !IsSecureEventInputEnabled(), Self.usesPlainKeyboardLayout(),
              let caretText = accessibility.readCaretText(excluding: panel) else { return }

        // Only a field that visibly holds what was just typed is trusted over the keystrokes. A typed character
        // must sit right before the caret; a backspace is trusted only once the field has proven itself.
        if let typed {
            let before = (caretText.text as NSString).substring(to: min(caretText.caret, (caretText.text as NSString).length))
            fieldMirrorsTyping = before.lowercased().hasSuffix(typed.lowercased())
        }
        guard fieldMirrorsTyping else { return }

        guard let word = WordExtractor.extractWordAroundCaret(in: caretText.text, caretUTF16Location: caretText.caret) else {
            // The caret touches no word (punctuation, an empty field): whatever the buffer thought is stale.
            buffer.reset()
            hideLive()
            return
        }

        let caretAtWordEnd = NSMaxRange(word.utf16Range) == caretText.caret
        // The keystrokes agree with the field: `refresh()` already shows the right thing.
        if caretAtWordEnd, word.word == buffer.word { return }
        // A field that lags behind the keystrokes (some Chrome/Electron builds) still shows a prefix of the word.
        if caretAtWordEnd, buffer.word.count > word.word.count,
           buffer.word.lowercased().hasPrefix(word.word.lowercased()) { return }
        if caretAtWordEnd { buffer.resync(word: word.word) }
        guard buffer.wordSerial != suppressedSerial,
              let found = matcher.suggestionsAroundCaret(
                  in: caretText.text,
                  caretUTF16Location: caretText.caret,
                  usage: usageStore.snapshot(),
                  limit: Self.liveLimit,
                  skinTone: skinTone()
              ) else {
            hideLive()
            return
        }
        presentCursorBar(context: caretText.context(found.extracted), matches: found.matches)
    }

    // MARK: Cursor (click / arrow back onto a word)

    private func scheduleCursorCheck(after delay: Duration) {
        cursorTask?.cancel()
        cursorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.cursorTask = nil
            self.presentForCursor()
        }
    }

    /// Looks at the word under the caret (never touching the text or clipboard) and pops the compact bar up
    /// for it, so a word that was typed earlier and skipped can still be turned into an emoji.
    private func presentForCursor() {
        guard Self.isEnabled, !isInserting, !isExplicitCaptureRunning(),
              !(panel.isShowing && panel.mode == .interactive),
              !IsSecureEventInputEnabled(), Self.usesPlainKeyboardLayout() else { return }

        guard let found = accessibility.captureAtCursor(
            excluding: panel,
            matcher: matcher,
            usage: usageStore.snapshot(),
            skinTone: skinTone()
        ) else {
            // Nothing worth suggesting here (or a selection / password field): drop a bar left from elsewhere.
            hideLive()
            return
        }

        buffer.reset()
        suppressedSerial = nil
        presentCursorBar(context: found.context, matches: found.matches)
    }

    /// Shows the bar for a word read from the field itself; its context holds the word's exact range.
    private func presentCursorBar(context: CaptureContext, matches: [EmojiMatch]) {
        presentTask?.cancel()
        presentTask = nil
        liveContext = context
        isCursorBar = true
        setContext(context)

        if panel.isShowing, panel.mode == .passive {
            panel.updatePassive(word: context.detectedWord, matches: matches)
        } else {
            panel.presentPassive(
                word: context.detectedWord,
                matches: matches,
                anchor: context.caretScreenRect,
                defaultAction: defaultAction()
            )
        }
    }

    // MARK: Explicit (⌃⇧E) mode

    /// Handles keys while the ⌃⇧E bar is up. Only active when the event tap delivers the keys; otherwise the
    /// panel is the key window and its own monitor handles them.
    private func handleInteractive(_ key: LiveKeyInput) -> Bool {
        guard panel.keysViaEventTap else { return false }
        let model = panel.model
        let opposite = key.modifiers.contains(.shift)
        let hasShortcutModifier = !key.modifiers.isDisjoint(with: .shortcut)

        // The user started typing a search: once the panel really owns the keyboard, let keys flow to its field.
        // Until activation finishes (it is asynchronous) keep typing out of the app underneath.
        if model.isEditing {
            if NSApp.isActive, panel.isKeyWindow { return false }
            return routeKeyWhileActivating(key)
        }

        switch key.keyCode {
        case kVK_Escape:
            panel.dismiss()
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            model.commitSelected(opposite: opposite)
            return true
        case kVK_Tab:
            model.commitSelected(opposite: true)
            return true
        case kVK_LeftArrow where !hasShortcutModifier:
            model.moveSelection(by: -1)
            return true
        case kVK_RightArrow where !hasShortcutModifier:
            model.moveSelection(by: 1)
            return true
        default:
            break
        }

        if !hasShortcutModifier {
            if let digit = key.quickPickDigit, digit <= model.matches.count {
                model.commit(index: digit - 1)
                return true
            }
            if let text = Self.typedLetters(key) {
                model.beginEditing(appending: text)
                panel.takeKeyboard()
                return true
            }
        }

        // Anything else changes the text under the bar (or moves the caret): the bar is stale now.
        panel.dismiss()
        return false
    }

    private func routeKeyWhileActivating(_ key: LiveKeyInput) -> Bool {
        let model = panel.model
        guard key.modifiers.isDisjoint(with: .shortcut) else { return false }
        switch key.keyCode {
        case kVK_Escape:
            panel.dismiss()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            model.commitSelected(opposite: key.modifiers.contains(.shift))
        case kVK_Tab:
            model.commitSelected(opposite: true)
        case kVK_LeftArrow:
            model.moveSelection(by: -1)
        case kVK_RightArrow:
            model.moveSelection(by: 1)
        case kVK_Delete:
            model.setQuery(String(model.query.dropLast()))
        default:
            guard let text = Self.printableText(key) else { return false }
            model.beginEditing(appending: text)
        }
        return true
    }

    // MARK: Key classification

    /// Maps a key press onto what it does to the word being typed.
    static func classify(_ key: LiveKeyInput) -> LiveTypingBuffer.Input {
        // Shortcuts (⌘, ⌃, ⌥) never extend a word; they usually move or change the text.
        if !key.modifiers.isDisjoint(with: .shortcut) { return .reset }

        switch key.keyCode {
        case kVK_Delete:
            return .backspace
        case kVK_ForwardDelete, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Escape,
             kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_Help:
            return .reset
        default:
            break
        }
        guard let text = printableText(key) else { return .reset }
        return .text(text)
    }

    /// The characters a key types, or `nil` for function keys and control characters.
    private static func printableText(_ key: LiveKeyInput) -> String? {
        guard !key.characters.isEmpty else { return nil }
        let isPrintable = key.characters.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
        }
        return isPrintable ? key.characters : nil
    }

    /// The characters of a key press that starts a search (`pizza`), or `nil` when it isn't a letter.
    private static func typedLetters(_ key: LiveKeyInput) -> String? {
        guard let text = printableText(key), text.count == 1, text.first?.isLetter == true else { return nil }
        return text
    }

    /// Input methods (Japanese, Chinese, Korean…) use digits to choose candidates and compose with raw keys,
    /// so live suggestions stay out of their way.
    private static func usesPlainKeyboardLayout() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, "TISPropertyInputSourceType" as CFString) else { return true }
        let type = Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        return type == "TISTypeKeyboardLayout"
    }
}
