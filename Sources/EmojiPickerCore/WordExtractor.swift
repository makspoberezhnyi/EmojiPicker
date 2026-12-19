import Foundation

/// How a picked emoji is applied to the word that was detected.
public enum InsertAction: String, Sendable, CaseIterable {
    /// Swap the detected word for the emoji.
    case replace
    /// Keep the word and add the emoji after it.
    case append

    public var opposite: InsertAction { self == .replace ? .append : .replace }
}

public struct ExtractedWord: Sendable, Equatable {
    /// The word, stripped of surrounding punctuation.
    public let word: String
    /// UTF-16 range of exactly `word` inside the source text.
    public let utf16Range: NSRange
    /// `true` when exactly one space/tab sits between the word (plus `suffix` punctuation) and the caret.
    public let hasTrailingWhitespace: Bool
    public let caretUTF16Location: Int
    /// Everything between the end of `word` and the caret (trailing punctuation and the optional single space).
    public let suffix: String

    public init(
        word: String,
        utf16Range: NSRange,
        hasTrailingWhitespace: Bool,
        caretUTF16Location: Int,
        suffix: String = ""
    ) {
        self.word = word
        self.utf16Range = utf16Range
        self.hasTrailingWhitespace = hasTrailingWhitespace
        self.caretUTF16Location = caretUTF16Location
        self.suffix = suffix
    }

    /// A "nothing detected" placeholder anchored at the caret, so callers can treat search mode uniformly.
    public static func empty(at caret: Int) -> ExtractedWord {
        ExtractedWord(
            word: "",
            utf16Range: NSRange(location: max(0, caret), length: 0),
            hasTrailingWhitespace: false,
            caretUTF16Location: max(0, caret),
            suffix: ""
        )
    }
}

/// The last word of a copied snippet plus whatever follows it.
public struct SnippetWord: Sendable, Equatable {
    public let word: String
    /// Text after the word up to the end of the snippet (punctuation / whitespace).
    public let suffix: String
}

public enum WordExtractor {
    // MARK: Public API

    /// Finds the word that ends at (or one space/tab before) the caret.
    ///
    /// Returns `nil` when the caret is at the start, out of bounds, directly after a newline,
    /// after two or more whitespace characters, or when the preceding token has no word characters.
    public static func extractWordBeforeCaret(in text: String, caretUTF16Location caret: Int) -> ExtractedWord? {
        let ns = text as NSString
        let length = ns.length
        guard caret > 0, caret <= length else { return nil }

        var end = caret
        var hasTrailingWhitespace = false

        let lastUnit = ns.character(at: end - 1)
        if isNewline(lastUnit) { return nil }
        if isWhitespace(lastUnit) {
            // Exactly one horizontal space/tab is tolerated.
            hasTrailingWhitespace = true
            end -= 1
            guard end > 0, !isWhitespace(ns.character(at: end - 1)) else { return nil }
        }

        var start = end
        while start > 0, !isWhitespace(ns.character(at: start - 1)) {
            start -= 1
        }

        guard let wordRange = lastWordRange(in: ns, token: NSRange(location: start, length: end - start)) else {
            return nil
        }

        let suffixRange = NSRange(location: NSMaxRange(wordRange), length: caret - NSMaxRange(wordRange))
        return ExtractedWord(
            word: ns.substring(with: wordRange),
            utf16Range: wordRange,
            hasTrailingWhitespace: hasTrailingWhitespace,
            caretUTF16Location: caret,
            suffix: ns.substring(with: suffixRange)
        )
    }

    /// Finds the word the caret touches: at its start (`|pizza`), inside it (`piz|za`) or at its end (`pizza|`).
    ///
    /// Unlike `extractWordBeforeCaret` this looks on **both** sides of the caret, which is what a mouse click
    /// or an arrow key leaves behind. `utf16Range` always covers the whole word, so replacing it swaps the
    /// entire word no matter where in it the caret sat. Returns `nil` when the caret is out of bounds, in
    /// whitespace on both sides, or only touches punctuation.
    ///
    /// `hasTrailingWhitespace` is `false` and `suffix` empty: nothing between the word and the caret is tracked,
    /// and `caretUTF16Location` is the caret as given.
    public static func extractWordAroundCaret(in text: String, caretUTF16Location caret: Int) -> ExtractedWord? {
        let ns = text as NSString
        let length = ns.length
        guard caret >= 0, caret <= length, length > 0 else { return nil }

        var left = caret
        while left > 0, !isWhitespace(ns.character(at: left - 1)) { left -= 1 }
        var right = caret
        while right < length, !isWhitespace(ns.character(at: right)) { right += 1 }
        guard right > left else { return nil }

        let token = NSRange(location: left, length: right - left)
        guard let range = wordRanges(in: ns, token: token).first(where: { $0.location <= caret && caret <= NSMaxRange($0) }) else {
            return nil
        }
        return ExtractedWord(
            word: ns.substring(with: range),
            utf16Range: range,
            hasTrailingWhitespace: false,
            caretUTF16Location: caret,
            suffix: ""
        )
    }

    /// The two-word phrase that ends with `word` (`"I love green hea|rt"` → `"green heart"`).
    ///
    /// The two words must be separated by exactly one space or tab, with no punctuation in between
    /// (`"green, heart"` is not a phrase). The result's `utf16Range` covers both words, so replacing it
    /// swaps the whole phrase; every other field is carried over from `word`.
    public static func extractPrecedingTwoWordPhrase(for word: ExtractedWord, in text: String) -> ExtractedWord? {
        let ns = text as NSString
        let length = ns.length
        let start = word.utf16Range.location
        guard !word.word.isEmpty, start >= 2, NSMaxRange(word.utf16Range) <= length,
              isHorizontalSpace(ns.character(at: start - 1)),
              !isWhitespace(ns.character(at: start - 2)) else { return nil }

        var tokenStart = start - 2
        while tokenStart > 0, !isWhitespace(ns.character(at: tokenStart - 1)) { tokenStart -= 1 }

        let token = NSRange(location: tokenStart, length: start - 1 - tokenStart)
        guard let previous = lastWordRange(in: ns, token: token), NSMaxRange(previous) == start - 1 else { return nil }

        let range = NSRange(location: previous.location, length: NSMaxRange(word.utf16Range) - previous.location)
        return ExtractedWord(
            word: ns.substring(with: range),
            utf16Range: range,
            hasTrailingWhitespace: word.hasTrailingWhitespace,
            caretUTF16Location: word.caretUTF16Location,
            suffix: word.suffix
        )
    }

    /// The two-word phrase that starts with `word` (`"gre|en heart"` → `"green heart"`): lets a click on the
    /// first word of a phrase find it too. Same separator rules as `extractPrecedingTwoWordPhrase`.
    public static func extractFollowingTwoWordPhrase(for word: ExtractedWord, in text: String) -> ExtractedWord? {
        let ns = text as NSString
        let length = ns.length
        let end = NSMaxRange(word.utf16Range)
        guard !word.word.isEmpty, end + 1 < length,
              isHorizontalSpace(ns.character(at: end)),
              !isWhitespace(ns.character(at: end + 1)) else { return nil }

        var tokenEnd = end + 1
        while tokenEnd < length, !isWhitespace(ns.character(at: tokenEnd)) { tokenEnd += 1 }

        let token = NSRange(location: end + 1, length: tokenEnd - end - 1)
        guard let next = wordRanges(in: ns, token: token).first, next.location == end + 1 else { return nil }

        let range = NSRange(location: word.utf16Range.location, length: NSMaxRange(next) - word.utf16Range.location)
        return ExtractedWord(
            word: ns.substring(with: range),
            utf16Range: range,
            hasTrailingWhitespace: false,
            caretUTF16Location: word.caretUTF16Location,
            suffix: ""
        )
    }

    /// The last valid word of a copied snippet (`"hello pizza"` → `"pizza"`).
    public static func extractWordFromCopiedSnippet(_ snippet: String) -> String? {
        extractLastWord(fromSnippet: snippet)?.word
    }

    /// Like `extractWordFromCopiedSnippet`, but also reports the text following the word so a caller
    /// can select and re-type it when replacing.
    public static func extractLastWord(fromSnippet snippet: String) -> SnippetWord? {
        let ns = snippet as NSString
        var end = ns.length

        while end > 0 {
            while end > 0, isWhitespace(ns.character(at: end - 1)) { end -= 1 }
            guard end > 0 else { return nil }

            var start = end
            while start > 0, !isWhitespace(ns.character(at: start - 1)) { start -= 1 }

            if let wordRange = lastWordRange(in: ns, token: NSRange(location: start, length: end - start)) {
                return SnippetWord(
                    word: ns.substring(with: wordRange),
                    suffix: ns.substring(from: NSMaxRange(wordRange))
                )
            }
            end = start
        }
        return nil
    }

    // MARK: Internals

    private static func isWhitespace(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    private static func isNewline(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.newlines.contains(scalar)
    }

    /// A space or tab (anything whitespace that does not break the line).
    private static func isHorizontalSpace(_ unit: unichar) -> Bool {
        isWhitespace(unit) && !isNewline(unit)
    }

    private enum ScalarKind {
        case letterOrNumber
        case mark
        case joiner  // apostrophe / hyphen: kept only between word characters
        case other
    }

    private static func kind(of scalar: Unicode.Scalar) -> ScalarKind {
        switch scalar.value {
        case 0x27, 0x2019, 0x2D, 0x2010, 0x2011:
            return .joiner
        case 0xFE00...0xFE0F, 0xE0100...0xE01EF, 0x20E3, 0x200D:
            return .other  // variation selectors, keycap enclosure, ZWJ belong to emoji, not words
        default:
            break
        }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return .letterOrNumber
        case .nonspacingMark, .spacingMark, .enclosingMark:
            return .mark
        default:
            return .other
        }
    }

    /// Every word inside a whitespace-free `token`, in order, with exact UTF-16 ranges.
    /// Uses the same word definition as `lastWordRange`.
    private static func wordRanges(in ns: NSString, token: NSRange) -> [NSRange] {
        guard token.length > 0 else { return [] }

        struct Item {
            let kind: ScalarKind
            let offset: Int
            let length: Int
        }

        var items: [Item] = []
        var offset = token.location
        for scalar in ns.substring(with: token).unicodeScalars {
            let length = scalar.utf16.count
            items.append(Item(kind: kind(of: scalar), offset: offset, length: length))
            offset += length
        }

        var ranges: [NSRange] = []
        var index = 0
        while index < items.count {
            guard items[index].kind == .letterOrNumber else {
                index += 1
                continue
            }
            var last = index
            while last + 1 < items.count {
                let next = items[last + 1]
                if next.kind == .letterOrNumber || next.kind == .mark {
                    last += 1
                } else if next.kind == .joiner, last + 2 < items.count, items[last + 2].kind == .letterOrNumber {
                    last += 2
                } else {
                    break
                }
            }
            let start = items[index].offset
            ranges.append(NSRange(location: start, length: items[last].offset + items[last].length - start))
            index = last + 1
        }
        return ranges
    }

    /// Finds the last word inside a whitespace-free `token`, returning its exact UTF-16 range.
    /// A word is a run of letters/digits (plus combining marks), allowing a single internal
    /// apostrophe or hyphen (`don't`, `thumbs-up`). Surrounding punctuation and symbols are excluded.
    private static func lastWordRange(in ns: NSString, token: NSRange) -> NSRange? {
        guard token.length > 0 else { return nil }

        struct Item {
            let kind: ScalarKind
            let offset: Int
            let length: Int
        }

        var items: [Item] = []
        var offset = token.location
        for scalar in ns.substring(with: token).unicodeScalars {
            let length = scalar.utf16.count
            items.append(Item(kind: kind(of: scalar), offset: offset, length: length))
            offset += length
        }

        func isWord(_ item: Item) -> Bool { item.kind == .letterOrNumber || item.kind == .mark }

        // Last letter/digit in the token anchors the word.
        guard let anchor = items.lastIndex(where: { $0.kind == .letterOrNumber }) else { return nil }

        // Marks directly after the anchor (decomposed accents) are part of the word.
        var last = anchor
        while last + 1 < items.count, items[last + 1].kind == .mark { last += 1 }

        var first = anchor
        while first > 0 {
            let previous = items[first - 1]
            if isWord(previous) {
                first -= 1
            } else if previous.kind == .joiner, first >= 2, isWord(items[first - 2]) {
                first -= 2
            } else {
                break
            }
        }

        let start = items[first].offset
        let end = items[last].offset + items[last].length
        return NSRange(location: start, length: end - start)
    }
}

// MARK: - Insertion planning

public struct InsertionPlan: Sendable, Equatable {
    /// Range (UTF-16, in the original text) to overwrite.
    public let range: NSRange
    /// Text to put there.
    public let text: String

    public init(range: NSRange, text: String) {
        self.range = range
        self.text = text
    }
}

public enum InsertionPlanner {
    /// Translates "pick this emoji with this action" into a concrete text edit.
    /// - `.replace`: the word's range becomes the emoji.
    /// - `.append`: a zero-length edit at the caret; a leading space is added unless one already precedes the caret.
    /// - No detected word: the emoji is simply inserted at the caret.
    public static func plan(for extracted: ExtractedWord, emoji: String, action: InsertAction) -> InsertionPlan {
        if extracted.word.isEmpty {
            return InsertionPlan(range: NSRange(location: extracted.caretUTF16Location, length: 0), text: emoji)
        }
        switch action {
        case .replace:
            return InsertionPlan(range: extracted.utf16Range, text: emoji)
        case .append:
            return InsertionPlan(
                range: NSRange(location: extracted.caretUTF16Location, length: 0),
                text: extracted.hasTrailingWhitespace ? emoji : " \(emoji)"
            )
        }
    }

    /// How to apply an emoji when the only tools are keystrokes plus the pasteboard
    /// (Chrome, Electron, terminals — no direct text access).
    public struct KeystrokePlan: Sendable, Equatable {
        /// Number of `Shift+←` presses (grapheme clusters) to select before pasting.
        public let selectBackCount: Int
        /// Text to paste over that selection (or at the caret when the count is zero).
        public let text: String

        public init(selectBackCount: Int, text: String) {
            self.selectBackCount = selectBackCount
            self.text = text
        }
    }

    /// - `.replace`: select the word *and* whatever followed it up to the caret, then paste
    ///   `emoji + suffix`, so trailing punctuation and spacing survive untouched.
    /// - `.append`: paste at the caret, with a leading space unless one already precedes it.
    public static func keystrokePlan(word: String, suffix: String, emoji: String, action: InsertAction) -> KeystrokePlan {
        guard !word.isEmpty else { return KeystrokePlan(selectBackCount: 0, text: emoji) }
        switch action {
        case .replace:
            return KeystrokePlan(selectBackCount: word.count + suffix.count, text: emoji + suffix)
        case .append:
            let endsWithSpace = suffix.last.map { $0.isWhitespace && !$0.isNewline } ?? false
            return KeystrokePlan(selectBackCount: 0, text: endsWithSpace ? emoji : " \(emoji)")
        }
    }
}
