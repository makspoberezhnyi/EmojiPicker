import XCTest
@testable import EmojiPickerCore

// MARK: - LiveTypingBuffer

final class TwoWordBufferTests: XCTestCase {
    private func typed(_ text: String) -> LiveTypingBuffer {
        var buffer = LiveTypingBuffer()
        for character in text { buffer.apply(.text(String(character))) }
        return buffer
    }

    func testSingleWordHasNoPhrase() {
        let buffer = typed("green")
        XCTAssertNil(buffer.previousWord)
        XCTAssertNil(buffer.twoWordPhrase)
    }

    func testWordPlusSpaceStillHasNoPreviousWord() {
        let buffer = typed("green ")
        XCTAssertEqual(buffer.word, "green")
        XCTAssertEqual(buffer.trailingSpaceCount, 1)
        XCTAssertNil(buffer.previousWord)
        XCTAssertNil(buffer.twoWordPhrase)
    }

    func testStartingSecondWordRemembersFirst() {
        let buffer = typed("green h")
        XCTAssertEqual(buffer.previousWord, "green")
        XCTAssertEqual(buffer.word, "h")
        XCTAssertEqual(buffer.trailingSpaceCount, 0)
    }

    func testTwoWordPhrase() {
        let buffer = typed("green heart")
        XCTAssertEqual(buffer.previousWord, "green")
        XCTAssertEqual(buffer.word, "heart")
        XCTAssertEqual(buffer.twoWordPhrase, "green heart")
    }

    func testPhraseSurvivesOneTrailingSpace() {
        let buffer = typed("green heart ")
        XCTAssertEqual(buffer.twoWordPhrase, "green heart")
        XCTAssertTrue(buffer.hasTrailingSpace)
    }

    func testPhraseSlidesAlongThreeWords() {
        let buffer = typed("i love pizza")
        XCTAssertEqual(buffer.twoWordPhrase, "love pizza")
    }

    func testDoubleSpaceClearsBothWords() {
        let buffer = typed("green  ")
        XCTAssertEqual(buffer.word, "")
        XCTAssertNil(buffer.previousWord)
        XCTAssertNil(buffer.twoWordPhrase)

        let after = typed("green  heart")
        XCTAssertNil(after.previousWord)
        XCTAssertNil(after.twoWordPhrase)
    }

    func testPunctuationClearsBothWords() {
        var buffer = typed("green heart")
        buffer.apply(.text("!"))
        XCTAssertEqual(buffer.word, "")
        XCTAssertNil(buffer.previousWord)
        XCTAssertNil(buffer.twoWordPhrase)

        let afterComma = typed("green, heart")
        XCTAssertNil(afterComma.previousWord)
    }

    func testResetClearsBothWords() {
        var buffer = typed("green heart")
        buffer.apply(.reset)
        XCTAssertEqual(buffer.word, "")
        XCTAssertNil(buffer.previousWord)
        XCTAssertNil(buffer.twoWordPhrase)
    }

    func testBackspaceWithinSecondWordKeepsPhrase() {
        var buffer = typed("green heart")
        buffer.apply(.backspace)
        XCTAssertEqual(buffer.word, "hear")
        XCTAssertEqual(buffer.twoWordPhrase, "green hear")
    }

    func testBackspaceAcrossSpaceBoundaryRestoresFirstWord() {
        var buffer = typed("green h")
        buffer.apply(.backspace)
        // Back at "green ": the first word is current again, with its one trailing space.
        XCTAssertEqual(buffer.word, "green")
        XCTAssertEqual(buffer.trailingSpaceCount, 1)
        XCTAssertNil(buffer.previousWord)
        XCTAssertNil(buffer.twoWordPhrase)

        // …and typing continues naturally.
        buffer.apply(.text("h"))
        XCTAssertEqual(buffer.twoWordPhrase, "green h")
    }

    func testBackspaceOverTrailingSpaceKeepsPhrase() {
        var buffer = typed("green heart ")
        buffer.apply(.backspace)
        XCTAssertEqual(buffer.twoWordPhrase, "green heart")
        XCTAssertFalse(buffer.hasTrailingSpace)
    }
}

// MARK: - WordExtractor

final class CursorWordExtractorTests: XCTestCase {
    private func around(_ text: String, _ caret: Int) -> ExtractedWord? {
        WordExtractor.extractWordAroundCaret(in: text, caretUTF16Location: caret)
    }

    func testCaretAtStartMiddleAndEndOfWord() throws {
        let text = "pizza"
        for caret in 0...5 {
            let found = try XCTUnwrap(around(text, caret), "caret \(caret)")
            XCTAssertEqual(found.word, "pizza")
            XCTAssertEqual(found.utf16Range, NSRange(location: 0, length: 5))
            XCTAssertEqual(found.caretUTF16Location, caret)
        }
    }

    func testPicksTheWordUnderTheCaretInASentence() throws {
        let text = "I want pizza now"
        let middle = try XCTUnwrap(around(text, 10)) // piz|za
        XCTAssertEqual(middle.word, "pizza")
        XCTAssertEqual(middle.utf16Range, NSRange(location: 7, length: 5))

        let start = try XCTUnwrap(around(text, 7)) // |pizza
        XCTAssertEqual(start.word, "pizza")

        let end = try XCTUnwrap(around(text, 12)) // pizza|
        XCTAssertEqual(end.word, "pizza")
    }

    func testCaretBetweenTwoWordsBelongsToBothSides() throws {
        // "pizza| cake" ends pizza; "pizza |cake" starts cake.
        XCTAssertEqual(try XCTUnwrap(around("pizza cake", 5)).word, "pizza")
        XCTAssertEqual(try XCTUnwrap(around("pizza cake", 6)).word, "cake")
    }

    func testCaretInWhitespaceOnlyReturnsNil() {
        XCTAssertNil(around("pizza  cake", 6))
        XCTAssertNil(around("   ", 1))
        XCTAssertNil(around("", 0))
    }

    func testOutOfBoundsReturnsNil() {
        XCTAssertNil(around("pizza", -1))
        XCTAssertNil(around("pizza", 6))
    }

    func testEmojiBeforeWord() throws {
        let text = "🍕pizza" // 🍕 is two UTF-16 units
        let found = try XCTUnwrap(around(text, 4))
        XCTAssertEqual(found.word, "pizza")
        XCTAssertEqual(found.utf16Range, NSRange(location: 2, length: 5))
    }

    func testPunctuationIsNotPartOfTheWord() throws {
        let found = try XCTUnwrap(around("(pizza!)", 3))
        XCTAssertEqual(found.word, "pizza")
        XCTAssertEqual(found.utf16Range, NSRange(location: 1, length: 5))
        XCTAssertNil(around("(pizza!)", 8)) // caret after the closing paren touches only punctuation
    }

    func testInternalApostropheAndHyphenStayInTheWord() throws {
        XCTAssertEqual(try XCTUnwrap(around("don't stop", 2)).word, "don't")
        XCTAssertEqual(try XCTUnwrap(around("a thumbs-up b", 6)).word, "thumbs-up")
    }

    func testWordBeforeCaretIsUnchanged() throws {
        let found = try XCTUnwrap(WordExtractor.extractWordBeforeCaret(in: "I want pizza ", caretUTF16Location: 13))
        XCTAssertEqual(found.word, "pizza")
        XCTAssertTrue(found.hasTrailingWhitespace)
    }

    // MARK: Phrases

    func testPrecedingPhraseFromMiddleOfSecondWord() throws {
        let text = "I love green heart"
        let word = try XCTUnwrap(around(text, 16)) // hea|rt
        let phrase = try XCTUnwrap(WordExtractor.extractPrecedingTwoWordPhrase(for: word, in: text))
        XCTAssertEqual(phrase.word, "green heart")
        XCTAssertEqual(phrase.utf16Range, NSRange(location: 7, length: 11))
        XCTAssertEqual(phrase.caretUTF16Location, word.caretUTF16Location)
        XCTAssertEqual(phrase.hasTrailingWhitespace, word.hasTrailingWhitespace)
        XCTAssertEqual(phrase.suffix, word.suffix)
    }

    func testPrecedingPhraseCarriesTrailingSpaceInfoFromWord() throws {
        let text = "green heart "
        let word = try XCTUnwrap(WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: 12))
        let phrase = try XCTUnwrap(WordExtractor.extractPrecedingTwoWordPhrase(for: word, in: text))
        XCTAssertEqual(phrase.word, "green heart")
        XCTAssertEqual(phrase.utf16Range, NSRange(location: 0, length: 11))
        XCTAssertTrue(phrase.hasTrailingWhitespace)
        XCTAssertEqual(phrase.suffix, " ")
    }

    func testPrecedingPhraseAcceptsATab() throws {
        let text = "green\theart"
        let word = try XCTUnwrap(around(text, 8))
        XCTAssertEqual(WordExtractor.extractPrecedingTwoWordPhrase(for: word, in: text)?.word, "green\theart")
    }

    func testNoPrecedingPhraseAcrossPunctuationDoubleSpaceOrNewline() throws {
        for text in ["green, heart", "green  heart", "green\nheart", "green (heart", "heart"] {
            let word = try XCTUnwrap(around(text, text.utf16.count), text)
            XCTAssertEqual(word.word, "heart", text)
            XCTAssertNil(WordExtractor.extractPrecedingTwoWordPhrase(for: word, in: text), text)
        }
    }

    func testFollowingPhraseFromFirstWord() throws {
        let text = "I love green heart please"
        let word = try XCTUnwrap(around(text, 9)) // gre|en
        XCTAssertEqual(word.word, "green")
        let phrase = try XCTUnwrap(WordExtractor.extractFollowingTwoWordPhrase(for: word, in: text))
        XCTAssertEqual(phrase.word, "green heart")
        XCTAssertEqual(phrase.utf16Range, NSRange(location: 7, length: 11))
        XCTAssertEqual(phrase.caretUTF16Location, 9)
    }

    func testNoFollowingPhraseAtEndOrAcrossPunctuation() throws {
        for text in ["green", "green ", "green, heart", "green  heart", "green\nheart", "green (heart"] {
            let word = try XCTUnwrap(around(text, 2), text)
            XCTAssertNil(WordExtractor.extractFollowingTwoWordPhrase(for: word, in: text), text)
        }
    }

    func testWholePhraseRangeIsReplacedByTheEmoji() throws {
        let text = "I love green heart!"
        let word = try XCTUnwrap(around(text, 9)) // gre|en
        let phrase = try XCTUnwrap(WordExtractor.extractFollowingTwoWordPhrase(for: word, in: text))
        let plan = InsertionPlanner.plan(for: phrase, emoji: "💚", action: .replace)
        XCTAssertEqual((text as NSString).replacingCharacters(in: plan.range, with: plan.text), "I love 💚!")
    }

    func testClickInsideWordReplacesTheWholeWord() throws {
        let text = "I want pizza now"
        let found = try XCTUnwrap(around(text, 9)) // pi|zza
        let plan = InsertionPlanner.plan(for: found, emoji: "🍕", action: .replace)
        XCTAssertEqual((text as NSString).replacingCharacters(in: plan.range, with: plan.text), "I want 🍕 now")
    }
}

// MARK: - EmojiMatcher

final class TwoWordMatcherTests: XCTestCase {
    private static let matcher: EmojiMatcher = {
        let entries = try! EmojiCatalog.renderable(EmojiCatalog.loadBundled())
        return EmojiMatcher(entries: entries)
    }()

    private func live(_ text: String) -> [String] {
        Self.matcher.liveSuggestions(for: text).map(\.entry.emoji)
    }

    func testBundledCatalogHasTheNewColourHeartsAndPhrases() {
        let emojis = Set(Self.matcher.entries.map(\.emoji))
        for emoji in ["🩷", "🩵", "🩶", "🤎", "🌭", "🍨", "🐈‍⬛", "🐻‍❄️", "🟢", "🔴", "🔵", "🟡", "🟣", "🟠", "⚫", "⚪"] {
            XCTAssertTrue(emojis.contains(emoji), emoji)
        }
    }

    func testColourHeartsResolveToTheirOwnEmoji() {
        XCTAssertEqual(live("green heart").first, "💚")
        XCTAssertEqual(live("red heart").first, "❤️")
        XCTAssertEqual(live("orange heart").first, "🧡")
        XCTAssertEqual(live("yellow heart").first, "💛")
        XCTAssertEqual(live("blue heart").first, "💙")
        XCTAssertEqual(live("purple heart").first, "💜")
        XCTAssertEqual(live("black heart").first, "🖤")
        XCTAssertEqual(live("white heart").first, "🤍")
        XCTAssertEqual(live("pink heart").first, "🩷")
        XCTAssertEqual(live("brown heart").first, "🤎")
        XCTAssertEqual(live("grey heart").first, "🩶")
        XCTAssertEqual(live("gray heart").first, "🩶")
        XCTAssertEqual(live("broken heart").first, "💔")
        XCTAssertEqual(live("two hearts").first, "💕")
    }

    func testFireHeartAliases() {
        XCTAssertEqual(live("fire heart").first, "❤️‍🔥")
        XCTAssertEqual(live("burning heart").first, "❤️‍🔥")
        XCTAssertEqual(live("heart on fire").first, "❤️‍🔥")
    }

    func testCommonTwoWordEmoji() {
        XCTAssertEqual(live("thumbs up").first, "👍")
        XCTAssertEqual(live("thumbs down").first, "👎")
        XCTAssertEqual(live("ice cream").first, "🍦")
        XCTAssertTrue(live("ice cream").contains("🍨"))
        XCTAssertEqual(live("hot dog").first, "🌭")
        XCTAssertEqual(live("french fries").first, "🍟")
        XCTAssertEqual(live("birthday cake").first, "🎂")
        XCTAssertEqual(live("red flag").first, "🚩")
        XCTAssertEqual(live("mind blown").first, "🤯")
        XCTAssertEqual(live("hot pepper").first, "🌶️")
        XCTAssertEqual(live("light bulb").first, "💡")
        XCTAssertEqual(live("alarm clock").first, "⏰")
        XCTAssertEqual(live("clapping hands").first, "👏")
        XCTAssertEqual(live("folded hands").first, "🙏")
        XCTAssertEqual(live("waving hand").first, "👋")
        XCTAssertEqual(live("check mark").first, "✅")
        XCTAssertEqual(live("cross mark").first, "❌")
        XCTAssertEqual(live("stop sign").first, "🛑")
        XCTAssertEqual(live("money bag").first, "💰")
        XCTAssertEqual(live("party popper").first, "🎉")
        XCTAssertEqual(live("black cat").first, "🐈‍⬛")
        XCTAssertEqual(live("polar bear").first, "🐻‍❄️")
        XCTAssertEqual(live("water wave").first, "🌊")
    }

    func testColourCircles() {
        XCTAssertEqual(live("green circle").first, "🟢")
        XCTAssertEqual(live("red circle").first, "🔴")
        XCTAssertEqual(live("blue circle").first, "🔵")
        XCTAssertEqual(live("yellow circle").first, "🟡")
        XCTAssertEqual(live("purple circle").first, "🟣")
        XCTAssertEqual(live("orange circle").first, "🟠")
        XCTAssertEqual(live("black circle").first, "⚫")
        XCTAssertEqual(live("white circle").first, "⚪")
    }

    func testCaseAndWordOrderDoNotMatter() {
        XCTAssertEqual(live("Green Heart").first, "💚")
        XCTAssertEqual(live("heart green").first, "💚")
        XCTAssertEqual(live("thumbs-up").first, "👍")
    }

    func testPhraseWordsBypassTheSingleWordStopList() {
        // "back" is a stop word on its own, but "back arrow" is a specific emoji phrase.
        XCTAssertTrue(LiveSuggestionPolicy.stopWords.contains("back"))
        XCTAssertTrue(live("back").isEmpty)
        XCTAssertEqual(live("back arrow").first, "🔙")
        XCTAssertEqual(live("green heart").first, "💚")
    }

    func testFillerWordsNeverFormAPhrase() {
        XCTAssertTrue(live("love pizza").isEmpty)
        XCTAssertTrue(live("want pizza").isEmpty)
        XCTAssertTrue(live("want heart").isEmpty)
        XCTAssertTrue(live("love heart").isEmpty)
        XCTAssertTrue(live("my pizza").isEmpty)
        XCTAssertTrue(live("i love").isEmpty)
        XCTAssertTrue(live("really good").isEmpty)
    }

    func testCallerFallsBackToTheSingleWord() {
        // "I want pizza" → phrase "want pizza" does not match, so the last word alone does.
        XCTAssertTrue(live("want pizza").isEmpty)
        XCTAssertEqual(live("pizza").first, "🍕")
        XCTAssertTrue(live("want heart").isEmpty)
        XCTAssertEqual(live("heart").first, "❤️")
    }

    func testUnrelatedWordPairsDoNotMatch() {
        XCTAssertTrue(live("hello world").isEmpty)
        XCTAssertTrue(live("green banana").isEmpty)
        XCTAssertTrue(live("heart heart").isEmpty)
        XCTAssertTrue(live("green h").isEmpty)
    }

    func testSingleWordBehaviourIsUnchanged() {
        XCTAssertEqual(live("pizza").first, "🍕")
        XCTAssertEqual(live("fire").first, "🔥")
        XCTAssertTrue(live("the").isEmpty)
        XCTAssertTrue(live("good").isEmpty)
    }

    // MARK: Cursor

    private func cursor(_ text: String, _ caret: Int) -> CursorSuggestion? {
        Self.matcher.suggestionsAroundCaret(in: text, caretUTF16Location: caret)
    }

    func testClickingEitherHalfOfAPhraseSuggestsIt() throws {
        let text = "I love green heart a lot"
        for caret in [7, 9, 12, 13, 15, 18] { // anywhere on "green" or "heart"
            let found = try XCTUnwrap(cursor(text, caret), "caret \(caret)")
            XCTAssertEqual(found.extracted.word, "green heart")
            XCTAssertEqual(found.extracted.utf16Range, NSRange(location: 7, length: 11))
            XCTAssertEqual(found.matches.first?.entry.emoji, "💚")
        }
    }

    func testClickingWordFallsBackFromNonPhraseToSingleWord() throws {
        let text = "I want pizza"
        let found = try XCTUnwrap(cursor(text, 9)) // pi|zza
        XCTAssertEqual(found.extracted.word, "pizza")
        XCTAssertEqual(found.extracted.utf16Range, NSRange(location: 7, length: 5))
        XCTAssertEqual(found.matches.first?.entry.emoji, "🍕")
        XCTAssertEqual(found.extracted.caretUTF16Location, 12) // append lands after the word, not mid-word
    }

    func testClickingWordWithoutEmojiOffersNothing() {
        XCTAssertNil(cursor("I want pizza", 3)) // "want": stop word
        XCTAssertNil(cursor("zzzzz qqqqq", 2))
        XCTAssertNil(cursor("   ", 1))
    }

    func testClickedWordReplacementKeepsSurroundingText() throws {
        let text = "I want pizza now"
        let found = try XCTUnwrap(cursor(text, 8))
        let plan = InsertionPlanner.plan(for: found.extracted, emoji: "🍕", action: .replace)
        XCTAssertEqual((text as NSString).replacingCharacters(in: plan.range, with: plan.text), "I want 🍕 now")

        let append = InsertionPlanner.plan(for: found.extracted, emoji: "🍕", action: .append)
        XCTAssertEqual((text as NSString).replacingCharacters(in: append.range, with: append.text), "I want pizza 🍕 now")
    }
}
