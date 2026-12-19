import AppKit
import ApplicationServices
import Carbon.HIToolbox
import EmojiPickerCore

// MARK: - Capture context

/// Everything needed to put an emoji back where the user was typing.
struct CaptureContext {
    enum Source {
        /// A text view in our own app (e.g. the menu bar's "Try it here" field). Works without Accessibility access.
        case localTextView(NSTextView, extracted: ExtractedWord)
        /// A standard text element in another app that exposes its value and selection.
        case accessibility(app: NSRunningApplication?, element: AXUIElement, extracted: ExtractedWord)
        /// An element that hides its text (Chrome, Electron, VS Code, terminals): the word was read by
        /// selecting it, copying and restoring the clipboard. `suffix` is the text between the word and the caret.
        case clipboardFallback(app: NSRunningApplication?, word: String, hasTrailingSpace: Bool, suffix: String)
        /// No word could be read; the picker opens in search mode.
        case none(app: NSRunningApplication?)
    }

    let source: Source
    /// The word that seeds the search; empty in search mode.
    let detectedWord: String
    /// Caret (or word) rectangle in AppKit screen coordinates (origin bottom-left).
    let caretScreenRect: NSRect

    /// `true` when inserting means driving another app, which needs the Accessibility permission.
    var needsAccessibilityToInsert: Bool {
        if case .localTextView = source { return false }
        return true
    }
}

// MARK: - Thin AX wrappers

enum AX {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func axValue(_ value: CFTypeRef?, type: AXValueType) -> AXValue? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        return AXValueGetType(axValue) == type ? axValue : nil
    }

    static func range(_ element: AXUIElement, _ attribute: String) -> CFRange? {
        guard let axValue = axValue(value(element, attribute), type: .cfRange) else { return nil }
        var range = CFRange()
        return AXValueGetValue(axValue, .cfRange, &range) ? range : nil
    }

    static func rect(_ element: AXUIElement, _ attribute: String) -> CGRect? {
        guard let axValue = axValue(value(element, attribute), type: .cgRect) else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(axValue, .cgRect, &rect) ? rect : nil
    }

    static func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let axValue = axValue(value(element, attribute), type: .cgPoint) else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(axValue, .cgPoint, &point) ? point : nil
    }

    static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let axValue = axValue(value(element, attribute), type: .cgSize) else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(axValue, .cgSize, &size) ? size : nil
    }

    /// Bounds of a character range, in AX screen coordinates (origin top-left of the primary display).
    static func bounds(of range: CFRange, in element: AXUIElement) -> CGRect? {
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            parameter,
            &result
        ) == .success, let axValue = axValue(result, type: .cgRect) else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(axValue, .cgRect, &rect) ? rect : nil
    }

    @discardableResult
    static func set(_ element: AXUIElement, _ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(element, attribute as CFString, value) == .success
    }

    @discardableResult
    static func setRange(_ element: AXUIElement, _ attribute: String, _ range: NSRange) -> Bool {
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &cfRange) else { return false }
        return set(element, attribute, value)
    }
}

// MARK: - Controller

@MainActor
final class AccessibilityController {
    private let pasteboard = NSPasteboard.general

    // MARK: Permission

    var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt and opens the Accessibility pane of System Settings.
    func requestAccess() {
        // The literal is `kAXTrustedCheckOptionPrompt`; the constant itself is shared mutable
        // global state, which Swift 6 refuses to touch.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Capture

    /// Works out which word the user just typed and where the caret is.
    /// With a `matcher`, a two-word phrase that names an emoji (`green heart`) is preferred over its last word.
    /// Returns `nil` only when the focused field is a password field (nothing should be offered there).
    func capture(excluding panel: NSWindow?, matcher: EmojiMatcher? = nil) async -> CaptureContext? {
        // 1. A text view in our own app: no permission needed.
        if NSApp.isActive,
           let window = NSApp.keyWindow, window !== panel,
           let textView = window.firstResponder as? NSTextView {
            return captureLocal(textView, phraseMatcher: matcher)
        }

        let frontApp = externalFrontmostApp()

        // Our app is active but nothing editable is focused: there is no foreign field to read.
        if NSApp.isActive || !isTrusted {
            return CaptureContext(
                source: .none(app: frontApp),
                detectedWord: "",
                caretScreenRect: mouseRect()
            )
        }

        // 2. Another app, through the Accessibility API.
        guard let focused = focusedElement(of: frontApp) else {
            return CaptureContext(source: .none(app: frontApp), detectedWord: "", caretScreenRect: mouseRect())
        }

        // Password fields report the `AXSecureTextField` subrole; never offer emoji (or read text) there.
        if AX.string(focused, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
            || AX.string(focused, kAXRoleAttribute) == kAXSecureTextFieldSubrole {
            return nil
        }

        if let text = AX.string(focused, kAXValueAttribute),
           let selection = AX.range(focused, kAXSelectedTextRangeAttribute) {
            let length = (text as NSString).length
            let caret = min(max(0, selection.location + selection.length), length)
            let extracted = Self.extractBeforeCaret(in: text, caret: caret, phraseMatcher: matcher)
            let rect = axAnchorRect(for: focused, extracted: extracted) ?? mouseRect()
            return CaptureContext(
                source: .accessibility(app: frontApp, element: focused, extracted: extracted),
                detectedWord: extracted.word,
                caretScreenRect: rect
            )
        }

        // 3. The field hides its text from us: read the word by selecting and copying it.
        return await captureViaClipboard(app: frontApp, element: focused, phraseMatcher: matcher)
    }

    /// The word before the caret, widened to the two-word phrase that ends there when `phraseMatcher` knows
    /// that phrase (`"green heart"`); otherwise just the word. With no matcher it is always the single word.
    private static func extractBeforeCaret(in text: String, caret: Int, asPhrase: Bool) -> ExtractedWord {
        guard let word = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caret) else {
            return .empty(at: caret)
        }
        guard asPhrase else { return word }
        return WordExtractor.extractPrecedingTwoWordPhrase(for: word, in: text) ?? word
    }

    private static func extractBeforeCaret(in text: String, caret: Int, phraseMatcher: EmojiMatcher?) -> ExtractedWord {
        guard let word = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caret) else {
            return .empty(at: caret)
        }
        if let phraseMatcher,
           let phrase = WordExtractor.extractPrecedingTwoWordPhrase(for: word, in: text),
           !phraseMatcher.liveSuggestions(for: phrase.word, limit: 1).isEmpty {
            return phrase
        }
        return word
    }

    /// Where the live (as-you-type) bar should go, and how to insert into it, for a word (or two-word phrase,
    /// `"green heart"`) we already know from watching the keystrokes. Unlike `capture`, this NEVER selects or copies anything in the target app.
    ///
    /// The target app handles each keystroke a moment after we see it, so the text is read after a short
    /// delay and checked against `word`; if the app never agrees (or hides its text), the keystroke-based
    /// `.clipboardFallback` is used, which needs nothing but the word and whether a space follows it.
    /// Returns `nil` in password fields and when there is nothing to anchor to.
    func captureLive(word: String, hasTrailingSpace: Bool, excluding panel: NSWindow?) async -> CaptureContext? {
        let suffix = hasTrailingSpace ? " " : ""
        let isPhrase = word.contains(" ")

        func agrees(_ extracted: ExtractedWord) -> Bool {
            extracted.word.caseInsensitiveCompare(word) == .orderedSame
                && extracted.hasTrailingWhitespace == hasTrailingSpace
                && extracted.suffix == suffix
        }

        // 1. A text view in our own app: no permission needed.
        if NSApp.isActive, let window = NSApp.keyWindow, window !== panel,
           let textView = window.firstResponder as? NSTextView {
            for attempt in 0..<3 {
                try? await Task.sleep(for: .milliseconds(attempt == 0 ? 20 : 35))
                let context = captureLocal(textView, asPhrase: isPhrase)
                if case let .localTextView(_, extracted) = context.source, agrees(extracted) { return context }
            }
            return nil
        }

        // Without Accessibility access there is no way to find, or type into, another app.
        guard isTrusted, !NSApp.isActive else { return nil }
        let frontApp = externalFrontmostApp()

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.15)
        guard let focused = focusedElement(of: frontApp) else { return nil }
        AXUIElementSetMessagingTimeout(focused, 0.15)

        if AX.string(focused, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
            || AX.string(focused, kAXRoleAttribute) == kAXSecureTextFieldSubrole {
            return nil
        }

        // 2. The field exposes its text: confirm it holds the word we saw typed, then insert through AX.
        var anchor: NSRect?
        for attempt in 0..<3 {
            try? await Task.sleep(for: .milliseconds(attempt == 0 ? 30 : 40))
            guard let text = AX.string(focused, kAXValueAttribute),
                  let selection = AX.range(focused, kAXSelectedTextRangeAttribute) else { break }

            let length = (text as NSString).length
            let caret = min(max(0, selection.location + selection.length), length)
            let extracted = Self.extractBeforeCaret(in: text, caret: caret, asPhrase: isPhrase)
            anchor = axAnchorRect(for: focused, extracted: extracted)
            if agrees(extracted) {
                return CaptureContext(
                    source: .accessibility(app: frontApp, element: focused, extracted: extracted),
                    detectedWord: extracted.word,
                    caretScreenRect: anchor ?? mouseRect()
                )
            }
        }

        // 3. Chrome, Electron, VS Code, terminals… the text is hidden (or lags behind). We know the word from the
        //    keystrokes, so it can be replaced by selecting it back and pasting, with nothing to copy first.
        return CaptureContext(
            source: .clipboardFallback(app: frontApp, word: word, hasTrailingSpace: hasTrailingSpace, suffix: suffix),
            detectedWord: word,
            caretScreenRect: anchor ?? caretRectFromSelection(of: focused) ?? elementFrameRect(focused) ?? mouseRect()
        )
    }

    /// The previous glyph's rectangle for apps that report a selection range but hide their text.
    private func caretRectFromSelection(of element: AXUIElement) -> NSRect? {
        guard let selection = AX.range(element, kAXSelectedTextRangeAttribute) else { return nil }
        let caret = max(0, selection.location + selection.length)
        var candidates: [CFRange] = []
        if caret > 0 { candidates.append(CFRange(location: caret - 1, length: 1)) }
        candidates.append(CFRange(location: caret, length: 0))
        for range in candidates {
            if let axRect = AX.bounds(of: range, in: element) {
                let rect = appKitRect(fromAX: axRect)
                if isUsable(rect), onSomeScreen(rect) { return rect }
            }
        }
        return nil
    }

    func captureLocal(_ textView: NSTextView, asPhrase: Bool = false, phraseMatcher: EmojiMatcher? = nil) -> CaptureContext {
        let text = textView.string
        let length = (text as NSString).length
        let caret = min(NSMaxRange(textView.selectedRange()), length)
        let extracted = asPhrase
            ? Self.extractBeforeCaret(in: text, caret: caret, asPhrase: true)
            : Self.extractBeforeCaret(in: text, caret: caret, phraseMatcher: phraseMatcher)

        return CaptureContext(
            source: .localTextView(textView, extracted: extracted),
            detectedWord: extracted.word,
            caretScreenRect: localAnchorRect(in: textView, caret: caret)
        )
    }

    /// The caret's rectangle in a local text view, falling back to the previous glyph and then the mouse.
    private func localAnchorRect(in textView: NSTextView, caret: Int, word: NSRange? = nil) -> NSRect {
        if let word, word.length > 0 {
            let wordRect = textView.firstRect(forCharacterRange: word, actualRange: nil)
            if isUsable(wordRect) { return wordRect }
        }
        var rect = textView.firstRect(forCharacterRange: NSRange(location: caret, length: 0), actualRange: nil)
        if !isUsable(rect), caret > 0 {
            // A caret at the very end of the text can report an empty rect; use the previous glyph's trailing edge.
            let previous = textView.firstRect(forCharacterRange: NSRange(location: caret - 1, length: 1), actualRange: nil)
            if isUsable(previous) {
                rect = NSRect(x: previous.maxX, y: previous.minY, width: 0, height: previous.height)
            }
        }
        return isUsable(rect) ? rect : mouseRect()
    }

    // MARK: Cursor (click / arrow back onto a word)

    /// Looks at the word, or two-word phrase, the caret rests on right now: after a click, or after arrowing
    /// back into earlier text. Purely **non-destructive**: it never sends ⌘C or touches the clipboard or the
    /// selection, so it only works where the text is readable (own text views, standard Accessibility fields).
    ///
    /// Returns `nil` when there is nothing to offer: a password field, a read-only element, a text selection
    /// (the user dragged to highlight something), no word under the caret, or no emoji for it.
    func captureAtCursor(
        excluding panel: NSWindow?,
        matcher: EmojiMatcher,
        usage: UsageSnapshot,
        skinTone: SkinTone = .none
    ) -> (context: CaptureContext, matches: [EmojiMatch])? {
        guard let caretText = readCaretText(excluding: panel),
              let found = matcher.suggestionsAroundCaret(
                  in: caretText.text,
                  caretUTF16Location: caretText.caret,
                  usage: usage,
                  skinTone: skinTone
              ) else { return nil }
        return (caretText.context(found.extracted), found.matches)
    }

    /// The text of the focused, editable field and where its caret is, read without touching the text, the
    /// selection or the clipboard. `nil` when the field hides its text (Chrome, Electron, terminals), is a
    /// password field, has a selection, or nothing editable is focused.
    struct CaretText {
        let text: String
        let caret: Int
        /// Builds the insertion context for a word found in `text`.
        let context: (ExtractedWord) -> CaptureContext
    }

    func readCaretText(excluding panel: NSWindow?) -> CaretText? {
        // 1. A text view in our own app.
        if NSApp.isActive {
            guard let window = NSApp.keyWindow, window !== panel,
                  let textView = window.firstResponder as? NSTextView,
                  textView.isEditable, !(textView.delegate is NSSecureTextField) else { return nil }
            let selection = textView.selectedRange()
            guard selection.length == 0 else { return nil }
            return CaretText(text: textView.string, caret: selection.location) { [unowned self] extracted in
                CaptureContext(
                    source: .localTextView(textView, extracted: extracted),
                    detectedWord: extracted.word,
                    caretScreenRect: localAnchorRect(
                        in: textView,
                        caret: NSMaxRange(extracted.utf16Range),
                        word: extracted.utf16Range
                    )
                )
            }
        }

        // 2. Another app, through the Accessibility API.
        guard isTrusted else { return nil }
        let frontApp = externalFrontmostApp()
        guard let focused = focusedElement(of: frontApp) else { return nil }
        AXUIElementSetMessagingTimeout(focused, 0.15)

        if AX.string(focused, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
            || AX.string(focused, kAXRoleAttribute) == kAXSecureTextFieldSubrole {
            return nil
        }
        // Only fields we could type into: read-only text (a terminal, a web page body) gets no bar.
        guard isEditableTextElement(focused),
              let text = AX.string(focused, kAXValueAttribute),
              let selection = AX.range(focused, kAXSelectedTextRangeAttribute),
              selection.length == 0, selection.location >= 0 else { return nil }

        let length = (text as NSString).length
        guard length <= Self.maxCursorTextLength, selection.location <= length else { return nil }
        return CaretText(text: text, caret: selection.location) { [unowned self] extracted in
            CaptureContext(
                source: .accessibility(app: frontApp, element: focused, extracted: extracted),
                detectedWord: extracted.word,
                caretScreenRect: axAnchorRect(for: focused, extracted: extracted) ?? mouseRect()
            )
        }
    }

    /// Reading the whole value of a huge document on every click would be wasteful; skip those.
    private static let maxCursorTextLength = 400_000

    private func isEditableTextElement(_ element: AXUIElement) -> Bool {
        for attribute in [kAXSelectedTextAttribute, kAXValueAttribute] {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success, settable.boolValue {
                return true
            }
        }
        return false
    }

    private func captureViaClipboard(
        app: NSRunningApplication?,
        element: AXUIElement,
        phraseMatcher: EmojiMatcher?
    ) async -> CaptureContext {
        let anchor = elementFrameRect(element) ?? mouseRect()

        await KeySynth.waitForModifierRelease()

        let snapshot = PasteboardSnapshot()
        let changeCountBefore = pasteboard.changeCount

        // Select the word before the caret (two words when a phrase like "green heart" may be there) and copy it.
        KeySynth.tap(kVK_LeftArrow, flags: [.maskAlternate, .maskShift], times: phraseMatcher == nil ? 1 : 2)
        try? await Task.sleep(for: .milliseconds(25))
        KeySynth.tap(kVK_ANSI_C, flags: .maskCommand)

        var copied = false
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(10))
            if pasteboard.changeCount != changeCountBefore {
                copied = true
                break
            }
        }

        var snippet: String?
        if copied {
            snippet = pasteboard.string(forType: .string)
            // Collapse the selection back to its right edge, which is where the caret was.
            // Only done when something was actually selected, so an empty field is never nudged.
            KeySynth.tap(kVK_RightArrow)
            // Put the user's clipboard back — but only if we actually replaced it. Rewriting an untouched
            // pasteboard would be needless churn (and could lose types that cannot be re-created).
            snapshot.restore()
        }

        guard let snippet, let found = WordExtractor.extractLastWord(fromSnippet: snippet), isSingleSpaceOrLess(found.suffix) else {
            return CaptureContext(source: .none(app: app), detectedWord: "", caretScreenRect: anchor)
        }

        // The copied text may hold a whole phrase ("green heart"): prefer it when it names an emoji.
        let extracted = Self.extractBeforeCaret(
            in: snippet,
            caret: (snippet as NSString).length,
            phraseMatcher: phraseMatcher
        )
        if extracted.word.contains(" ") {
            return CaptureContext(
                source: .clipboardFallback(
                    app: app,
                    word: extracted.word,
                    hasTrailingSpace: extracted.hasTrailingWhitespace,
                    suffix: extracted.suffix
                ),
                detectedWord: extracted.word,
                caretScreenRect: anchor
            )
        }

        let hasTrailingSpace = found.suffix.last.map { $0.isWhitespace } ?? false
        return CaptureContext(
            source: .clipboardFallback(
                app: app,
                word: found.word,
                hasTrailingSpace: hasTrailingSpace,
                suffix: found.suffix
            ),
            detectedWord: found.word,
            caretScreenRect: anchor
        )
    }

    /// Mirrors `WordExtractor`: a newline, or two or more trailing spaces, mean "no current word".
    private func isSingleSpaceOrLess(_ suffix: String) -> Bool {
        if suffix.contains(where: \.isNewline) { return false }
        let trailing = suffix.reversed().prefix(while: \.isWhitespace).count
        return trailing <= 1
    }

    // MARK: Insertion

    /// Applies `emoji` to the captured context. The suggestion panel must already be dismissed.
    func insert(emoji: String, action: InsertAction, context: CaptureContext) async {
        switch context.source {
        case let .localTextView(textView, extracted):
            insertLocally(emoji: emoji, action: action, textView: textView, extracted: extracted)

        case let .accessibility(app, element, extracted):
            guard isTrusted else { copyToClipboard(emoji); return }
            await bringToFront(app)
            switch await insertViaAccessibility(emoji: emoji, action: action, element: element, extracted: extracted) {
            case .inserted:
                return
            case .selectedOnly:
                // The app selected the word but ignored the new text (Slack, Notion, Discord, many web
                // editors report success and drop it). The word is selected, so typing replaces it.
                await KeySynth.waitForModifierRelease()
                await typeOrPaste(InsertionPlanner.plan(for: extracted, emoji: emoji, action: action).text)
            case .refused:
                let plan = InsertionPlanner.keystrokePlan(
                    word: extracted.word,
                    suffix: extracted.suffix,
                    emoji: emoji,
                    action: action
                )
                await pasteViaKeystrokes(plan, app: app, alreadyFront: true)
            }

        case let .clipboardFallback(app, word, _, suffix):
            guard isTrusted else { copyToClipboard(emoji); return }
            let plan = InsertionPlanner.keystrokePlan(word: word, suffix: suffix, emoji: emoji, action: action)
            await pasteViaKeystrokes(plan, app: app, alreadyFront: false)

        case let .none(app):
            guard isTrusted else { copyToClipboard(emoji); return }
            let plan = InsertionPlanner.KeystrokePlan(selectBackCount: 0, text: emoji)
            await pasteViaKeystrokes(plan, app: app, alreadyFront: false)
        }
    }

    /// Leaves `text` on the pasteboard for a manual ⌘V (used when we are not allowed to type for the user).
    func copyToClipboard(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func insertLocally(emoji: String, action: InsertAction, textView: NSTextView, extracted: ExtractedWord) {
        let length = (textView.string as NSString).length
        var plan = InsertionPlanner.plan(for: extracted, emoji: emoji, action: action)
        if NSMaxRange(plan.range) > length {
            // The text changed under us; fall back to inserting at the current caret.
            plan = InsertionPlan(range: textView.selectedRange(), text: emoji)
        }
        textView.insertText(plan.text, replacementRange: plan.range)
        // The suggestion panel took key status; hand it back so the user can keep typing.
        textView.window?.makeKey()
    }

    private enum AXInsertResult {
        /// The text field now holds the emoji.
        case inserted
        /// The word got selected, but the app silently dropped the new text: the selection is still the word.
        case selectedOnly
        /// The app refused, and the caret was put back where it was.
        case refused
    }

    /// Sets the selection and the selected text directly, then reads the field back to make sure the app
    /// really applied it. Many apps answer `.success` to the write and ignore it, which used to leave the
    /// word selected with no emoji.
    private func insertViaAccessibility(
        emoji: String,
        action: InsertAction,
        element: AXUIElement,
        extracted: ExtractedWord
    ) async -> AXInsertResult {
        let plan = InsertionPlanner.plan(for: extracted, emoji: emoji, action: action)
        let before = AX.string(element, kAXValueAttribute)
        guard AX.setRange(element, kAXSelectedTextRangeAttribute, plan.range) else { return .refused }
        guard AX.set(element, kAXSelectedTextAttribute, plan.text as CFString) else {
            // Put the caret back so the keystroke fallback starts from a known position.
            AX.setRange(element, kAXSelectedTextRangeAttribute, NSRange(location: extracted.caretUTF16Location, length: 0))
            return .refused
        }

        // No readable value to check against: trust the app.
        guard let before else { return .inserted }
        for attempt in 0..<4 {
            try? await Task.sleep(for: .milliseconds(attempt == 0 ? 25 : 40))
            guard let after = AX.string(element, kAXValueAttribute) else { return .inserted }
            if Self.contains(plan.text, at: plan.range.location, in: after), after != before { return .inserted }
        }

        // Unchanged. If the word is still selected, typing over it finishes the job; otherwise start over.
        if let selection = AX.range(element, kAXSelectedTextRangeAttribute),
           selection.location == plan.range.location, selection.length == plan.range.length {
            return .selectedOnly
        }
        AX.setRange(element, kAXSelectedTextRangeAttribute, NSRange(location: extracted.caretUTF16Location, length: 0))
        return .refused
    }

    private static func contains(_ inserted: String, at location: Int, in text: String) -> Bool {
        let ns = text as NSString
        let length = (inserted as NSString).length
        guard location >= 0, location + length <= ns.length else { return false }
        return ns.substring(with: NSRange(location: location, length: length)) == inserted
    }

    /// Selects backwards with Shift+←, then types the emoji over the selection.
    private func pasteViaKeystrokes(_ plan: InsertionPlanner.KeystrokePlan, app: NSRunningApplication?, alreadyFront: Bool) async {
        if !alreadyFront { await bringToFront(app) }
        await KeySynth.waitForModifierRelease()

        if plan.selectBackCount > 0 {
            KeySynth.tap(kVK_LeftArrow, flags: .maskShift, times: plan.selectBackCount)
            // Let the app apply the selection before the text arrives.
            try? await Task.sleep(for: .milliseconds(35))
        }
        await typeOrPaste(plan.text)
    }

    /// Types `text` as a Unicode keyboard event, which needs no clipboard and lands in practically every app
    /// (Electron, Chrome, terminals, native fields). Very long text goes through the clipboard instead.
    private func typeOrPaste(_ text: String) async {
        if KeySynth.type(text) { return }

        let snapshot = PasteboardSnapshot()
        let ourChangeCount = PasteboardSnapshot.writeTransient(text, to: pasteboard)
        try? await Task.sleep(for: .milliseconds(15))
        KeySynth.tap(kVK_ANSI_V, flags: .maskCommand)

        // Give the target time to read the pasteboard before we put the old contents back.
        try? await Task.sleep(for: .milliseconds(400))
        if pasteboard.changeCount == ourChangeCount {
            snapshot.restore()
        }
    }

    /// Makes sure `app` is frontmost and has had a moment to take key focus back from our panel.
    private func bringToFront(_ app: NSRunningApplication?) async {
        guard let app, !app.isTerminated else {
            try? await Task.sleep(for: .milliseconds(80))
            return
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            app.activate()
            for _ in 0..<30 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        try? await Task.sleep(for: .milliseconds(80))
    }

    // MARK: Geometry & lookup

    private func externalFrontmostApp() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app
    }

    private func focusedElement(of app: NSRunningApplication?) -> AXUIElement? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        func usable(_ element: AXUIElement?) -> AXUIElement? {
            guard let element else { return nil }
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            return pid == ownPID ? nil : element
        }

        if let element = usable(AX.element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)) {
            return element
        }
        // Some apps only answer when asked directly.
        if let app {
            return usable(AX.element(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute))
        }
        return nil
    }

    /// The word's rectangle if the app reports one, otherwise the previous glyph at the caret.
    private func axAnchorRect(for element: AXUIElement, extracted: ExtractedWord) -> NSRect? {
        var candidates: [CFRange] = []
        if !extracted.word.isEmpty {
            candidates.append(CFRange(location: extracted.utf16Range.location, length: extracted.utf16Range.length))
        }
        if extracted.caretUTF16Location > 0 {
            candidates.append(CFRange(location: extracted.caretUTF16Location - 1, length: 1))
        }
        candidates.append(CFRange(location: extracted.caretUTF16Location, length: 0))

        for range in candidates {
            if let axRect = AX.bounds(of: range, in: element) {
                let rect = appKitRect(fromAX: axRect)
                if isUsable(rect), onSomeScreen(rect) { return rect }
            }
        }
        return nil
    }

    /// The focused element's frame, but only when it is small enough to be a single-line field.
    private func elementFrameRect(_ element: AXUIElement) -> NSRect? {
        guard let origin = AX.point(element, kAXPositionAttribute),
              let size = AX.size(element, kAXSizeAttribute),
              size.height > 0, size.height <= 120 else { return nil }
        let rect = appKitRect(fromAX: CGRect(origin: origin, size: size))
        return onSomeScreen(rect) ? rect : nil
    }

    /// AX uses a top-left origin on the primary display; AppKit uses bottom-left.
    private func appKitRect(fromAX rect: CGRect) -> NSRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private func mouseRect() -> NSRect {
        let location = NSEvent.mouseLocation
        return NSRect(x: location.x, y: location.y - 10, width: 1, height: 20)
    }

    private func isUsable(_ rect: NSRect) -> Bool {
        rect.height > 0 && rect != .zero && rect.origin.x.isFinite && rect.origin.y.isFinite
    }

    private func onSomeScreen(_ rect: NSRect) -> Bool {
        let probe = NSPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.contains { $0.frame.contains(probe) }
    }
}
