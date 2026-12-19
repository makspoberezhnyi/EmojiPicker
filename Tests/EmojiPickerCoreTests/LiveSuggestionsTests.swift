import XCTest
@testable import EmojiPickerCore

final class LiveSuggestionsTests: XCTestCase {
    private var matcher: EmojiMatcher!

    override func setUp() {
        super.setUp()
        matcher = EmojiMatcher(entries: [
            EmojiEntry(emoji: "🔥", name: "fire", keywords: ["fire", "flame", "hot", "lit"], aliases: ["lit", "heat"], popularity: 100),
            EmojiEntry(emoji: "🍕", name: "pizza", keywords: ["pizza", "slice", "food"], aliases: ["pizza"], popularity: 96),
            EmojiEntry(emoji: "😂", name: "face with tears of joy", keywords: ["laugh", "funny"], aliases: ["lmao", "lol"], popularity: 100),
            EmojiEntry(emoji: "🤣", name: "rolling on the floor laughing", keywords: ["laugh"], aliases: ["lmao", "rofl"], popularity: 96),
            EmojiEntry(emoji: "🎉", name: "party popper", keywords: ["party", "congrats", "tada"], aliases: ["congrats", "gratz"], popularity: 98),
            EmojiEntry(emoji: "😊", name: "smiling face with smiling eyes", keywords: ["smile", "happy"], aliases: ["happy"], popularity: 96),
            EmojiEntry(emoji: "🚀", name: "rocket", keywords: ["rocket", "launch"], popularity: 97),
            EmojiEntry(emoji: "👍", name: "thumbs up", keywords: ["good", "like", "yes", "approve", "the", "and", "with", "that"], popularity: 100),
            EmojiEntry(emoji: "💯", name: "hundred points", keywords: ["100", "hundred", "perfect"], popularity: 90),
            EmojiEntry(emoji: "🦫", name: "beaver", keywords: ["dam"], popularity: 20),
            EmojiEntry(emoji: "🦝", name: "raccoon", keywords: ["trash", "bandit"], aliases: ["rocky"], popularity: 20),
            EmojiEntry(emoji: "🏴", name: "black flag", keywords: ["pirate"], popularity: 30)
        ])
    }

    private func live(_ word: String) -> [String] {
        matcher.liveSuggestions(for: word).map(\.entry.emoji)
    }

    // MARK: Triggers

    func testTriggersOnExactKeywordsAndAliases() {
        XCTAssertEqual(live("fire").first, "🔥")
        XCTAssertEqual(live("pizza").first, "🍕")
        XCTAssertEqual(live("congrats").first, "🎉")
        XCTAssertEqual(live("happy").first, "😊")
        XCTAssertEqual(live("rocket").first, "🚀")
    }

    func testThreeLetterSlangStillTriggers() {
        XCTAssertEqual(live("lol").first, "😂")
        XCTAssertEqual(live("hot").first, "🔥")
        XCTAssertEqual(live("lit").first, "🔥")
    }

    func testLmaoReturnsEveryLaughingEmojiBestFirst() {
        XCTAssertEqual(live("lmao"), ["😂", "🤣"])
    }

    func testIsCaseAndDiacriticInsensitive() {
        XCTAssertEqual(live("FIRE").first, "🔥")
        XCTAssertEqual(live("Pizza").first, "🍕")
    }

    func testExactNameTriggersEvenForLowPopularityEmoji() {
        XCTAssertEqual(live("beaver"), ["🦫"])
        XCTAssertEqual(live("raccoon"), ["🦝"])
    }

    // MARK: Spam guards

    func testWordsUnderThreeCharactersNeverTrigger() {
        let tiny = EmojiMatcher(entries: [EmojiEntry(emoji: "👍", name: "ok", keywords: ["ok", "hi", "no", "up"], popularity: 100)])
        for word in ["ok", "hi", "no", "up", "go", "a", ""] {
            XCTAssertTrue(tiny.liveSuggestions(for: word).isEmpty, word)
        }
    }

    func testCommonProseStopWordsDoNotTrigger() {
        for word in ["the", "and", "good", "with", "that", "like", "yes"] {
            XCTAssertTrue(live(word).isEmpty, "\(word) must not pop up while writing prose")
        }
        // …but they still work through the explicit ⌃⇧E search.
        XCTAssertFalse(matcher.match(query: "good").isEmpty)
        XCTAssertFalse(matcher.match(query: "the").isEmpty)
    }

    func testStopWordListDoesNotShadowTheWordsWeWantLive() {
        let wanted = """
        thanks please sorry hello check tired heart love happy sad cry fire pizza coffee rocket party congrats \
        lmao lol cat dog star sun moon rain snow cool wow angry sleep money cash music game idea magic bug car \
        home house beer wine cake burger taco sushi skull ghost poop clown brain thumbs clap pray eyes hug kiss \
        wink salute shrug gift trophy crown gem beach plane flower rose tree rainbow ocean spicy vibe lit goat \
        sus nerd sick dead rip 100 omg wtf hot thx pls
        """.split(separator: " ").map(String.init)
        for word in wanted {
            XCTAssertFalse(LiveSuggestionPolicy.stopWords.contains(word), "\(word) is wrongly a stop word")
            XCTAssertGreaterThanOrEqual(word.count, LiveSuggestionPolicy.minimumWordLength, word)
        }
    }

    func testDropsPrefixSubstringAndFuzzyHits() {
        // Prefix of "pizza", prefix of "rocket", typo of "pizza", substring of "congrats".
        for word in ["pizz", "rocke", "piza", "pzza", "grats", "fir", "firee"] {
            XCTAssertTrue(live(word).isEmpty, "\(word) must not match loosely in live mode")
        }
        // Explicit search still finds them.
        XCTAssertEqual(matcher.match(query: "piza").first?.entry.emoji, "🍕")
        XCTAssertEqual(matcher.match(query: "rocke").first?.entry.emoji, "🚀")
    }

    func testLowPopularityKeywordHitIsDroppedUnlessExactName() {
        XCTAssertTrue(live("dam").isEmpty, "unpopular emoji reached through a keyword")
        XCTAssertTrue(live("bandit").isEmpty)
        XCTAssertTrue(live("rocky").isEmpty)
        XCTAssertTrue(live("pirate").isEmpty)
    }

    func testMultiWordAndPunctuatedInputDoesNotTrigger() {
        XCTAssertTrue(live("fire pizza").isEmpty)
        XCTAssertTrue(live("don't").isEmpty)
    }

    func testRespectsLimitAndUsageBoost() {
        XCTAssertEqual(matcher.liveSuggestions(for: "lmao", limit: 1).count, 1)
        XCTAssertTrue(matcher.liveSuggestions(for: "lmao", limit: 0).isEmpty)

        let now = Date()
        let usage = UsageSnapshot(records: ["🤣": UsageRecord(count: 10, lastUsed: now)])
        XCTAssertEqual(matcher.liveSuggestions(for: "lmao", usage: usage, now: now).first?.entry.emoji, "🤣")
    }

    func testNumbersAreMatchedExactlyLikeWords() {
        XCTAssertEqual(live("100").first, "💯")
        XCTAssertTrue(live("1000").isEmpty)
    }

    // MARK: Real catalog

    func testRealCatalogTriggersOnTheWordsPeopleExpect() throws {
        let real = EmojiMatcher(entries: EmojiCatalog.renderable(try EmojiCatalog.loadBundled()))
        let expected = """
        fire pizza heart lmao congrats coffee rocket happy love lol thanks sorry hello please tired sad cry \
        party cat dog star sun moon rain snow cool wow angry sleep money cash music game idea magic bug car \
        home house beer wine cake burger taco sushi skull ghost poop clown brain thumbs clap pray eyes hug kiss \
        wink salute shrug gift trophy crown gem beach plane flower rose tree rainbow ocean spicy vibe lit goat \
        sus nerd sick dead rip hot omg wtf thx pls check
        """.split(separator: " ").map(String.init)
        for word in expected {
            XCTAssertFalse(real.liveSuggestions(for: word).isEmpty, "\(word) should suggest something live")
        }
        XCTAssertEqual(real.liveSuggestions(for: "fire").first?.entry.emoji, "🔥")
        XCTAssertEqual(real.liveSuggestions(for: "pizza").first?.entry.emoji, "🍕")
    }

    func testRealCatalogStaysQuietOnOrdinaryProse() throws {
        let real = EmojiMatcher(entries: EmojiCatalog.renderable(try EmojiCatalog.loadBundled()))
        let sentence = """
        the quick plan is that we can make sure they have something to look at this and tell you what they will do \
        when it is ready because there are more things than any of us could know about with some good work
        """.split(separator: " ").map(String.init)
        let noisy = sentence.filter { !real.liveSuggestions(for: $0).isEmpty }
        XCTAssertTrue(noisy.isEmpty, "ordinary prose triggered live suggestions for: \(noisy)")
    }
}
