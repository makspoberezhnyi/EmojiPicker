import Foundation

/// What the cursor is resting on: the text to replace and the emoji it can become.
public struct CursorSuggestion: Sendable, Equatable {
    /// The word or two-word phrase, with the exact range a pick replaces.
    public let extracted: ExtractedWord
    public let matches: [EmojiMatch]
}

extension EmojiMatcher {
    /// Suggestions for the word the caret touches (start, middle or end), as when the user clicks back onto a
    /// word they typed earlier or arrows onto it.
    ///
    /// Two-word phrases are tried first, so clicking either half of `green heart` offers 💚 for the whole
    /// phrase; if neither neighbouring phrase names an emoji, the single word is used (`want pizza` → `pizza`).
    /// Returns `nil` when nothing near the caret has a live suggestion.
    ///
    /// The returned `extracted` has its caret moved to the end of the replaced text, so `.append` always lands
    /// right after the word instead of in the middle of it.
    public func suggestionsAroundCaret(
        in text: String,
        caretUTF16Location caret: Int,
        usage: UsageSnapshot = UsageSnapshot(),
        limit: Int = 8,
        now: Date = Date(),
        skinTone: SkinTone = .none
    ) -> CursorSuggestion? {
        guard let word = WordExtractor.extractWordAroundCaret(in: text, caretUTF16Location: caret) else { return nil }

        let candidates = [
            WordExtractor.extractPrecedingTwoWordPhrase(for: word, in: text),
            WordExtractor.extractFollowingTwoWordPhrase(for: word, in: text),
            word
        ].compactMap { $0 }

        for candidate in candidates {
            let matches = liveSuggestions(for: candidate.word, usage: usage, limit: limit, now: now, skinTone: skinTone)
            guard !matches.isEmpty else { continue }
            let anchored = ExtractedWord(
                word: candidate.word,
                utf16Range: candidate.utf16Range,
                hasTrailingWhitespace: false,
                caretUTF16Location: NSMaxRange(candidate.utf16Range),
                suffix: ""
            )
            return CursorSuggestion(extracted: anchored, matches: matches)
        }
        return nil
    }
}
