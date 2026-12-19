import XCTest
@testable import EmojiPickerCore

final class LiveTypingBufferTests: XCTestCase {
    private func buffer(_ inputs: LiveTypingBuffer.Input...) -> LiveTypingBuffer {
        var buffer = LiveTypingBuffer()
        for input in inputs { buffer.apply(input) }
        return buffer
    }

    private func typed(_ text: String) -> LiveTypingBuffer {
        var buffer = LiveTypingBuffer()
        for character in text { buffer.apply(.text(String(character))) }
        return buffer
    }

    func testStartsEmpty() {
        let buffer = LiveTypingBuffer()
        XCTAssertEqual(buffer.word, "")
        XCTAssertEqual(buffer.trailingSpaceCount, 0)
        XCTAssertTrue(buffer.isEmpty)
    }

    func testAccumulatesLettersIntoWord() {
        let buffer = typed("pizza")
        XCTAssertEqual(buffer.word, "pizza")
        XCTAssertEqual(buffer.trailingSpaceCount, 0)
    }

    func testMultiCharacterTextEventIsHandledPerCharacter() {
        var buffer = LiveTypingBuffer()
        buffer.apply(.text("fire"))
        XCTAssertEqual(buffer.word, "fire")
    }

    func testSingleTrailingSpaceKeepsWordAlive() {
        let buffer = typed("fire ")
        XCTAssertEqual(buffer.word, "fire")
        XCTAssertEqual(buffer.trailingSpaceCount, 1)
        XCTAssertTrue(buffer.hasTrailingSpace)
    }

    func testSecondSpaceClearsTheBuffer() {
        let buffer = typed("fire  ")
        XCTAssertEqual(buffer.word, "")
        XCTAssertEqual(buffer.trailingSpaceCount, 0)
    }

    func testTypingAfterTrailingSpaceStartsNewWord() {
        let buffer = typed("fire pizza")
        XCTAssertEqual(buffer.word, "pizza")
        XCTAssertEqual(buffer.trailingSpaceCount, 0)
    }

    func testLeadingSpaceDoesNothing() {
        let buffer = typed(" ")
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertEqual(buffer.trailingSpaceCount, 0)
    }

    func testBackspaceRemovesLastCharacter() {
        var buffer = typed("pizzz")
        buffer.apply(.backspace)
        XCTAssertEqual(buffer.word, "pizz")
        buffer.apply(.text("a"))
        XCTAssertEqual(buffer.word, "pizza")
    }

    func testBackspaceOverTrailingSpaceRestoresWord() {
        var buffer = typed("fire ")
        buffer.apply(.backspace)
        XCTAssertEqual(buffer.word, "fire")
        XCTAssertEqual(buffer.trailingSpaceCount, 0)
    }

    func testBackspaceOnEmptyBufferIsHarmless() {
        var buffer = LiveTypingBuffer()
        buffer.apply(.backspace)
        XCTAssertTrue(buffer.isEmpty)
    }

    func testBackspacingWholeWordEmptiesBuffer() {
        var buffer = typed("ab")
        buffer.apply(.backspace)
        buffer.apply(.backspace)
        XCTAssertTrue(buffer.isEmpty)
    }

    func testPunctuationEndsTheWord() {
        for mark in [".", ",", "!", "?", ";", ":", "(", ")", "/", "\n"] {
            var buffer = typed("fire")
            buffer.apply(.text(mark))
            XCTAssertTrue(buffer.isEmpty, "\(mark.debugDescription) should reset the buffer")
        }
    }

    func testInternalApostropheAndHyphenStayInWord() {
        XCTAssertEqual(typed("don't").word, "don't")
        XCTAssertEqual(typed("thumbs-up").word, "thumbs-up")
    }

    func testLeadingApostropheOrHyphenIsNotAWord() {
        XCTAssertTrue(typed("-").isEmpty)
        XCTAssertTrue(typed("'").isEmpty)
    }

    func testResetInputsClearTheBuffer() {
        var buffer = typed("pizza")
        buffer.apply(.reset)
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertEqual(buffer.trailingSpaceCount, 0)

        buffer = typed("pizza ")
        buffer.apply(.reset)
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertEqual(buffer.trailingSpaceCount, 0)
    }

    func testDigitsJoinTheWordButDigitOnlyWordsAreNotLetters() {
        let number = typed("100")
        XCTAssertEqual(number.word, "100")
        XCTAssertFalse(number.containsLetter)

        let mixed = typed("cat2")
        XCTAssertEqual(mixed.word, "cat2")
        XCTAssertTrue(mixed.containsLetter)

        XCTAssertTrue(typed("fire").containsLetter)
    }

    func testWordSerialAdvancesOnlyWhenANewWordStarts() {
        var buffer = LiveTypingBuffer()
        buffer.apply(.text("fire"))
        let first = buffer.wordSerial
        buffer.apply(.text("s"))
        XCTAssertEqual(buffer.wordSerial, first, "extending a word keeps its serial")

        buffer.apply(.text(" "))
        XCTAssertEqual(buffer.wordSerial, first, "a trailing space keeps its serial")

        buffer.apply(.text("a"))
        XCTAssertGreaterThan(buffer.wordSerial, first, "typing after a space starts a new word")

        let second = buffer.wordSerial
        buffer.apply(.reset)
        buffer.apply(.text("b"))
        XCTAssertGreaterThan(buffer.wordSerial, second)
    }

    func testSameLettersAfterResetAreANewWord() {
        var buffer = typed("fire")
        let serial = buffer.wordSerial
        buffer.apply(.reset)
        buffer.apply(.text("fire"))
        XCTAssertNotEqual(buffer.wordSerial, serial)
    }

    func testNonBreakingSpaceActsLikeSpace() {
        let buffer = typed("fire\u{00A0}")
        XCTAssertEqual(buffer.word, "fire")
        XCTAssertEqual(buffer.trailingSpaceCount, 1)
    }

    // MARK: Resync (typo fixes, autocorrect)

    func testResyncAdoptsTheRealWordSoTypingExtendsIt() {
        var buffer = LiveTypingBuffer()
        buffer.apply(.reset)            // e.g. an arrow key back into "piza"
        buffer.apply(.text("z"))        // keystrokes alone only know "z"
        buffer.resync(word: "pizza")    // the field really holds "pizza"
        XCTAssertEqual(buffer.word, "pizza")
        buffer.apply(.text("s"))
        XCTAssertEqual(buffer.word, "pizzas")
        XCTAssertFalse(buffer.hasTrailingSpace)
    }

    func testResyncToADifferentWordStartsANewSerial() {
        var buffer = typed("teh")
        let serial = buffer.wordSerial
        buffer.resync(word: "the")
        XCTAssertNotEqual(buffer.wordSerial, serial)
        buffer.resync(word: "the")
        XCTAssertEqual(buffer.word, "the")
    }

    func testResyncDropsThePhraseHalf() {
        var buffer = typed("green hart")
        XCTAssertEqual(buffer.twoWordPhrase, "green hart")
        buffer.resync(word: "heart")
        XCTAssertNil(buffer.twoWordPhrase)
    }
}
