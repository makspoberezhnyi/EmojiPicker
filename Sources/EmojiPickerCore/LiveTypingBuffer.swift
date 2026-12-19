import Foundation

/// Tracks the word the user is typing right now, from the keystrokes alone (no access to the text field).
///
/// It mirrors how an iPhone keyboard behaves: the current word stays "live" for one trailing space,
/// so suggestions don't vanish the instant you hit the space bar. A second space, any punctuation,
/// Return/Tab/arrows, a shortcut or a mouse click all end the word.
public struct LiveTypingBuffer: Sendable, Equatable {
    /// One keystroke, already classified by the caller.
    public enum Input: Sendable, Equatable {
        /// Printable characters produced by a key press (usually one).
        case text(String)
        case backspace
        /// Anything that ends the current word: Return, Tab, Esc, arrows, Cmd/Ctrl/Opt shortcuts, mouse clicks, app switches.
        case reset
    }

    /// The word being typed (original casing), without trailing spaces.
    public private(set) var word = ""
    /// The word typed just before `word`, when exactly one space separated them (`"green"` while typing
    /// `"green heart"`). `nil` after anything that breaks the chain: a second space, punctuation, Return, Tab,
    /// arrows, shortcuts, clicks.
    public private(set) var previousWord: String?
    /// `0` while the caret is right after the word, `1` after exactly one space.
    public private(set) var trailingSpaceCount = 0
    /// Increments every time a new word starts. Lets callers remember "I dismissed the suggestions for *that* word".
    public private(set) var wordSerial = 0

    public init() {}

    public var isEmpty: Bool { word.isEmpty }
    public var hasTrailingSpace: Bool { trailingSpaceCount > 0 }

    /// `"green heart"` once two words were typed in a row, so `green` + `heart` can be looked up as one emoji
    /// phrase. `nil` while only one word exists.
    public var twoWordPhrase: String? {
        guard let prev = previousWord, !prev.isEmpty, !word.isEmpty else { return nil }
        return "\(prev) \(word)"
    }

    /// `true` when the word has at least one letter. Digit-only words (`"100"`, `"2024"`) are numbers,
    /// and a number must never be hijacked by the 1–9 quick-pick.
    public var containsLetter: Bool { word.contains(where: \.isLetter) }

    public mutating func apply(_ input: Input) {
        switch input {
        case .reset:
            reset()
        case .backspace:
            backspace()
        case let .text(text):
            for character in text { apply(character: character) }
        }
    }

    public mutating func reset() {
        word = ""
        previousWord = nil
        trailingSpaceCount = 0
    }

    /// Replaces the tracked word with the word really in the text field, read back through Accessibility.
    ///
    /// Keystrokes alone lose track of the word after a click, an arrow key or a fix in the middle of it
    /// (`piza` → arrow back → `pizza`), and when autocorrect rewrites it. Re-syncing lets the next
    /// keystroke extend the real word instead of a fragment. The caret must sit right after `word`.
    public mutating func resync(word newWord: String) {
        guard newWord != word || trailingSpaceCount != 0 else { return }
        if newWord.caseInsensitiveCompare(word) != .orderedSame { wordSerial += 1 }
        word = newWord
        previousWord = nil
        trailingSpaceCount = 0
    }

    // MARK: Internals

    private mutating func apply(character: Character) {
        if character == " " || character == "\u{00A0}" {
            space()
        } else if Self.isWordCharacter(character) {
            append(character)
        } else if (character == "'" || character == "’" || character == "-"), !word.isEmpty, trailingSpaceCount == 0 {
            // Internal apostrophe / hyphen ("don't", "thumbs-up").
            word.append(character)
        } else {
            // Punctuation, symbols, newlines, control characters.
            reset()
        }
    }

    private mutating func append(_ character: Character) {
        if trailingSpaceCount > 0 || word.isEmpty {
            // Crossing a single space keeps the finished word as the first half of a possible phrase.
            previousWord = (trailingSpaceCount > 0 && !word.isEmpty) ? word : nil
            word = ""
            trailingSpaceCount = 0
            wordSerial += 1
        }
        word.append(character)
    }

    private mutating func space() {
        if !word.isEmpty, trailingSpaceCount == 0 {
            trailingSpaceCount = 1
        } else {
            reset()
        }
    }

    private mutating func backspace() {
        if trailingSpaceCount > 0 {
            trailingSpaceCount = 0
        } else if !word.isEmpty {
            word.removeLast()
            if word.isEmpty, let previous = previousWord {
                // "green h" ⌫ is "green " again: step back onto the first word, so deleting feels natural.
                word = previous
                previousWord = nil
                trailingSpaceCount = 1
            }
        }
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}
