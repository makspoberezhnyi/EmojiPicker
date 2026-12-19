import XCTest
@testable import EmojiPickerCore

final class WordExtractorTests: XCTestCase {
    func testBasicWordAtEndOfString() {
        let text = "hello fire"
        let caretLocation = text.utf16.count
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caretLocation)
        XCTAssertEqual(result?.word, "fire")
        XCTAssertFalse(result?.hasTrailingWhitespace ?? true)
        XCTAssertEqual(result?.utf16Range, NSRange(location: 6, length: 4))
    }

    func testSingleTrailingSpace() {
        let text = "hello fire "
        let caretLocation = text.utf16.count
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caretLocation)
        XCTAssertEqual(result?.word, "fire")
        XCTAssertTrue(result?.hasTrailingWhitespace ?? false)
        XCTAssertEqual(result?.utf16Range, NSRange(location: 6, length: 4))
    }

    func testTwoTrailingSpaces() {
        let text = "hello fire  "
        let caretLocation = text.utf16.count
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caretLocation)
        XCTAssertNil(result)
    }

    func testNewlineBeforeCaret() {
        let text = "fire\n"
        let caretLocation = text.utf16.count
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caretLocation)
        XCTAssertNil(result)
    }

    func testMidSentenceCaret() {
        let text = "I love pizza today"
        let caretLocation = 12 // right after "pizza"
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caretLocation)
        XCTAssertEqual(result?.word, "pizza")
    }

    func testEmojiBeforeWord() {
        let text = "🔥 fire"
        let caretLocation = text.utf16.count
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caretLocation)
        XCTAssertEqual(result?.word, "fire")
        XCTAssertEqual(result?.utf16Range, NSRange(location: 3, length: 4))
    }

    func testPunctuationOnly() {
        let testCases = ["!!!", "...", ""]
        for text in testCases {
            let caretLocation = text.utf16.count
            let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caretLocation)
            XCTAssertNil(result)
        }
    }

    func testPunctuationAdjacentWord() {
        let testCases = [
            (text: "(fire)", expected: "fire"),
            (text: "hello, world", expected: "world")
        ]
        for (text, expected) in testCases {
            let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: text.utf16.count)
            XCTAssertEqual(result?.word, expected, "text: \(text)")
        }
    }

    func testRangeIsExactInsideSurroundingPunctuation() {
        let text = "(fire)"
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: text.utf16.count)
        XCTAssertEqual(result?.utf16Range, NSRange(location: 1, length: 4))
        XCTAssertEqual(result?.suffix, ")")
    }

    func testNumericToken() {
        let text = "100"
        let caretLocation = text.utf16.count
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caretLocation)
        XCTAssertEqual(result?.word, "100")
    }

    func testOutOfBoundsCaret() {
        let text = "hello"
        let testCases = [-1, 999]
        for caretLocation in testCases {
            let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: caretLocation)
            XCTAssertNil(result)
        }
    }

    func testExtractWordFromCopiedSnippet() {
        let testCases = [
            (input: "fire", expected: "fire"),
            (input: "fire ", expected: "fire"),
            (input: "  \n", expected: nil),
            (input: "hello pizza", expected: "pizza"),
            (input: "!!!", expected: nil)
        ]
        for (input, expected) in testCases {
            let result = WordExtractor.extractWordFromCopiedSnippet(input)
            XCTAssertEqual(result, expected)
        }
    }

    func testCaretAtStartReturnsNil() {
        XCTAssertNil(WordExtractor.extractWordBeforeCaret(in: "fire", caretUTF16Location: 0))
    }

    func testWordIsReadBeforeCaretNotAfter() {
        let text = "fire pizza"
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: 4)
        XCTAssertEqual(result?.word, "fire")
        XCTAssertEqual(result?.utf16Range, NSRange(location: 0, length: 4))
    }

    func testInternalApostropheAndHyphenAreKept() {
        for word in ["don't", "thumbs-up"] {
            let text = "so \(word)"
            let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: text.utf16.count)
            XCTAssertEqual(result?.word, word)
            XCTAssertEqual(result?.utf16Range, NSRange(location: 3, length: word.utf16.count))
        }
    }

    func testEmojiOnlyTokenIsNotAWord() {
        let text = "hi ❤️"
        XCTAssertNil(WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: text.utf16.count))
    }

    func testSingleTabCountsAsTrailingWhitespace() {
        let text = "fire\t"
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: text.utf16.count)
        XCTAssertEqual(result?.word, "fire")
        XCTAssertEqual(result?.hasTrailingWhitespace, true)
    }

    func testDecomposedAccentStaysInsideTheWord() {
        let text = "cafe\u{301}"
        let result = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: text.utf16.count)
        XCTAssertEqual(result?.utf16Range, NSRange(location: 0, length: 5))
    }

    func testSnippetKeepsTrailingPunctuationAsSuffix() {
        let snippet = WordExtractor.extractLastWord(fromSnippet: "hello fire. ")
        XCTAssertEqual(snippet, SnippetWord(word: "fire", suffix: ". "))
    }

    func testSnippetSkipsPunctuationOnlyTokens() {
        XCTAssertEqual(WordExtractor.extractWordFromCopiedSnippet("fire !!!"), "fire")
        XCTAssertNil(WordExtractor.extractWordFromCopiedSnippet(""))
    }

    // MARK: InsertionPlanner

    func testReplacePlanOverwritesTheWord() {
        let text = "hello fire "
        let extracted = WordExtractor.extractWordBeforeCaret(in: text, caretUTF16Location: text.utf16.count)!
        let plan = InsertionPlanner.plan(for: extracted, emoji: "🔥", action: .replace)
        XCTAssertEqual(plan, InsertionPlan(range: NSRange(location: 6, length: 4), text: "🔥"))
    }

    func testAppendPlanAddsLeadingSpaceOnlyWhenNeeded() {
        let noSpace = WordExtractor.extractWordBeforeCaret(in: "hello fire", caretUTF16Location: 10)!
        XCTAssertEqual(
            InsertionPlanner.plan(for: noSpace, emoji: "🔥", action: .append),
            InsertionPlan(range: NSRange(location: 10, length: 0), text: " 🔥")
        )
        let withSpace = WordExtractor.extractWordBeforeCaret(in: "hello fire ", caretUTF16Location: 11)!
        XCTAssertEqual(
            InsertionPlanner.plan(for: withSpace, emoji: "🔥", action: .append),
            InsertionPlan(range: NSRange(location: 11, length: 0), text: "🔥")
        )
    }

    func testPlanWithoutWordInsertsAtCaret() {
        let plan = InsertionPlanner.plan(for: .empty(at: 7), emoji: "🔥", action: .replace)
        XCTAssertEqual(plan, InsertionPlan(range: NSRange(location: 7, length: 0), text: "🔥"))
    }

    func testKeystrokePlanReplaceReselectsSuffixAndPastesItBack() {
        let plan = InsertionPlanner.keystrokePlan(word: "fire", suffix: ". ", emoji: "🔥", action: .replace)
        XCTAssertEqual(plan, InsertionPlanner.KeystrokePlan(selectBackCount: 6, text: "🔥. "))
    }

    func testKeystrokePlanAppend() {
        XCTAssertEqual(
            InsertionPlanner.keystrokePlan(word: "fire", suffix: "", emoji: "🔥", action: .append),
            InsertionPlanner.KeystrokePlan(selectBackCount: 0, text: " 🔥")
        )
        XCTAssertEqual(
            InsertionPlanner.keystrokePlan(word: "fire", suffix: " ", emoji: "🔥", action: .append),
            InsertionPlanner.KeystrokePlan(selectBackCount: 0, text: "🔥")
        )
    }

    func testKeystrokePlanWithoutWordJustPastes() {
        XCTAssertEqual(
            InsertionPlanner.keystrokePlan(word: "", suffix: "", emoji: "🔥", action: .replace),
            InsertionPlanner.KeystrokePlan(selectBackCount: 0, text: "🔥")
        )
    }
}
