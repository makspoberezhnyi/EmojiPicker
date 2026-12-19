import XCTest
@testable import EmojiPickerCore

final class EmojiMatcherTests: XCTestCase {
    var matcher: EmojiMatcher!
    var testEntries: [EmojiEntry]!

    override func setUp() {
        super.setUp()
        testEntries = [
            EmojiEntry(emoji: "🔥", name: "fire", keywords: ["fire", "flame"], aliases: ["flame"], popularity: 90),
            EmojiEntry(emoji: "🍕", name: "pizza", keywords: ["pizza", "slice"], popularity: 80),
            EmojiEntry(emoji: "❤️", name: "heart", keywords: ["heart", "love"], popularity: 100),
            EmojiEntry(emoji: "🚀", name: "rocket", keywords: ["rocket", "space"], popularity: 70),
            EmojiEntry(emoji: "☕", name: "coffee", keywords: ["coffee", "cafe", "tea"], popularity: 60)
        ]
        matcher = EmojiMatcher(entries: testEntries)
    }

    func testEmptyQuery() {
        let results = matcher.match(query: "", usage: UsageSnapshot())
        XCTAssertTrue(results.isEmpty)
    }

    func testExactKeywordMatch() {
        let results = matcher.match(query: "fire", usage: UsageSnapshot())
        XCTAssertEqual(results.first?.entry.emoji, "🔥")
    }

    func testExactAliasMatch() {
        let results = matcher.match(query: "flame", usage: UsageSnapshot())
        XCTAssertEqual(results.first?.entry.emoji, "🔥")
    }

    func testPrefixMatch() {
        let results = matcher.match(query: "fir", usage: UsageSnapshot())
        XCTAssertEqual(results.first?.entry.emoji, "🔥")
    }

    func testFuzzyMatch() {
        let results = matcher.match(query: "piza", usage: UsageSnapshot())
        XCTAssertEqual(results.first?.entry.emoji, "🍕")
    }

    func testCaseInsensitiveMatch() {
        let results = matcher.match(query: "FIRE", usage: UsageSnapshot())
        XCTAssertEqual(results.first?.entry.emoji, "🔥")
    }

    func testDiacriticInsensitiveMatch() {
        let accented = matcher.match(query: "café", usage: UsageSnapshot())
        let plain = matcher.match(query: "cafe", usage: UsageSnapshot())
        XCTAssertEqual(accented.first?.entry.emoji, "☕")
        XCTAssertEqual(plain.first?.entry.emoji, "☕")
    }

    func testRecencyBoost() {
        let now = Date()
        let usage = UsageSnapshot(records: [
            "🔥": UsageRecord(count: 1, lastUsed: now.addingTimeInterval(-86400)) // 1 day ago
        ])
        let results = matcher.match(query: "fire", usage: usage, now: now)
        XCTAssertEqual(results.first?.entry.emoji, "🔥")
        XCTAssertGreaterThan(results.first?.score ?? 0, 0.5)
    }

    func testPopularityTieBreaker() {
        let usage = UsageSnapshot()
        let results = matcher.match(query: "love", usage: usage)
        XCTAssertEqual(results.first?.entry.emoji, "❤️") // Higher popularity
    }

    func testLimitParameter() {
        let results = matcher.match(query: "e", usage: UsageSnapshot(), limit: 2)
        XCTAssertEqual(results.count, 2)
    }

    func testCatalogJSONDecoding() {
        let jsonData = """
        {
            \"schemaVersion\": 1,
            \"emojis\": [
                {
                    \"emoji\": \"🔥\",
                    \"name\": \"fire\",
                    \"keywords\": [\"fire\", \"flame\"],
                    \"aliases\": [\"flame\"],
                    \"popularity\": 90
                }
            ]
        }
        """
        let data = jsonData.data(using: .utf8)!
        let entries = try? EmojiCatalog.decode(from: data)
        XCTAssertNotNil(entries)
        XCTAssertEqual(entries?.first?.emoji, "🔥")
    }

    func testBundledCatalog() {
        let entries = try? EmojiCatalog.loadBundled()
        XCTAssertNotNil(entries)
        XCTAssertFalse(entries?.isEmpty ?? true)

        // Test common lookups
        let commonEmojis = ["fire", "pizza", "heart"]
        for emojiName in commonEmojis {
            let matcher = EmojiMatcher(entries: entries!)
            let results = matcher.match(query: emojiName, usage: UsageSnapshot())
            XCTAssertFalse(results.isEmpty, "Failed to find common emoji: \(emojiName)")
        }
    }

    func testUnrelatedQueryReturnsNothing() {
        XCTAssertTrue(matcher.match(query: "zzzzzz", usage: UsageSnapshot()).isEmpty)
        XCTAssertTrue(matcher.match(query: "qwertyuiop", usage: UsageSnapshot()).isEmpty)
    }

    func testWeakFuzzyMatchesAreDiscarded() {
        // Four letters away from every entry: must not produce filler results.
        XCTAssertTrue(matcher.match(query: "xylo", usage: UsageSnapshot()).isEmpty)
        // Two typos on a short word is too many.
        XCTAssertTrue(matcher.match(query: "pxzxa", usage: UsageSnapshot()).isEmpty)
    }

    func testExactKeywordBeatsExactAliasBeatsPrefix() {
        let entries = [
            EmojiEntry(emoji: "🅰️", name: "alpha", keywords: ["zoom"], aliases: [], popularity: 10),
            EmojiEntry(emoji: "🅱️", name: "beta", keywords: ["x"], aliases: ["zoom"], popularity: 99),
            EmojiEntry(emoji: "🅾️", name: "zoomer", keywords: [], aliases: [], popularity: 99),
            EmojiEntry(emoji: "🆎", name: "big zoom lens", keywords: [], aliases: [], popularity: 99)
        ]
        let results = EmojiMatcher(entries: entries).match(query: "zoom", usage: UsageSnapshot())
        XCTAssertEqual(results.map(\.entry.emoji), ["🅰️", "🅱️", "🅾️", "🆎"])
        XCTAssertEqual(results.first?.score, 100)
        XCTAssertEqual(results[1].score, 94)
        XCTAssertTrue((75...88).contains(results[2].score))
        XCTAssertTrue((62...72).contains(results[3].score))
    }

    func testPopularityBreaksTiesThenName() {
        let entries = [
            EmojiEntry(emoji: "🅱️", name: "bravo", keywords: ["nice"], popularity: 10),
            EmojiEntry(emoji: "🅰️", name: "alpha", keywords: ["nice"], popularity: 10),
            EmojiEntry(emoji: "🅾️", name: "omega", keywords: ["nice"], popularity: 80)
        ]
        let results = EmojiMatcher(entries: entries).match(query: "nice", usage: UsageSnapshot())
        XCTAssertEqual(results.map(\.entry.name), ["omega", "alpha", "bravo"])
    }

    func testUsageBoostIsBoundedAndReordersEqualMatches() {
        let now = Date()
        let entries = [
            EmojiEntry(emoji: "🅰️", name: "alpha", keywords: ["nice"], popularity: 90),
            EmojiEntry(emoji: "🅱️", name: "beta", keywords: ["nice"], popularity: 10)
        ]
        let usage = UsageSnapshot(records: ["🅱️": UsageRecord(count: 50, lastUsed: now)])
        let results = EmojiMatcher(entries: entries).match(query: "nice", usage: usage, now: now)
        XCTAssertEqual(results.first?.entry.emoji, "🅱️")
        XCTAssertLessThanOrEqual(results[0].score - 100, 15.0)
    }

    func testMultiWordQuery() {
        let entries = [EmojiEntry(emoji: "🚒", name: "fire engine", keywords: [], popularity: 15)]
        let matcher = EmojiMatcher(entries: entries)
        XCTAssertEqual(matcher.match(query: "fire engine").first?.entry.emoji, "🚒")
        XCTAssertEqual(matcher.match(query: "engine fire").first?.entry.emoji, "🚒")
        XCTAssertTrue(matcher.match(query: "fire pizza").isEmpty)
    }

    func testAbbreviationMatch() {
        XCTAssertEqual(matcher.match(query: "pzza").first?.entry.emoji, "🍕")
    }

    func testBundledCatalogFindsCuratedEmojis() throws {
        let matcher = EmojiMatcher(entries: try EmojiCatalog.loadBundled())
        XCTAssertEqual(matcher.match(query: "fire").first?.entry.emoji, "🔥")
        XCTAssertEqual(matcher.match(query: "pizza").first?.entry.emoji, "🍕")
        XCTAssertEqual(matcher.match(query: "café").first?.entry.emoji, "☕")
        XCTAssertEqual(matcher.match(query: "cafe").first?.entry.emoji, "☕")
        XCTAssertTrue(matcher.match(query: "zzzzzz").isEmpty)
    }

    func testBundledCatalogHasExpectedShape() throws {
        let entries = try EmojiCatalog.loadBundled()
        XCTAssertGreaterThan(entries.count, 1000)
        XCTAssertEqual(Set(entries.map(\.emoji)).count, entries.count)
    }

    func testBareArrayCatalogIsAccepted() throws {
        let json = #"[{"emoji":"🔥","name":"fire","keywords":["fire"]}]"#
        let entries = try EmojiCatalog.decode(from: Data(json.utf8))
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.popularity, 50)
    }

    func testWeakMatchesAreDroppedWhenAStrongMatchExists() {
        let entries = [
            EmojiEntry(emoji: "🐈", name: "cat", keywords: [], popularity: 15),
            EmojiEntry(emoji: "🪪", name: "identification card", keywords: [], popularity: 15),
            EmojiEntry(emoji: "🚗", name: "car", keywords: [], popularity: 15),
            EmojiEntry(emoji: "😿", name: "crying cat face", keywords: [], popularity: 15)
        ]
        let results = EmojiMatcher(entries: entries).match(query: "cat")
        XCTAssertEqual(results.map(\.entry.emoji), ["🐈", "😿"]) // exact, then word-boundary; no 🪪 / 🚗 filler
    }

    func testTypoStillFindsEmojiWhenNothingBetterMatched() {
        let entries = [
            EmojiEntry(emoji: "❤️", name: "heart", keywords: [], popularity: 15),
            EmojiEntry(emoji: "📊", name: "bar chart", keywords: [], popularity: 15)
        ]
        let results = EmojiMatcher(entries: entries).match(query: "hart")
        XCTAssertTrue(results.map(\.entry.emoji).contains("❤️"))
    }

    func testBundledRocketReturnsOnlyTheRocket() throws {
        let matcher = EmojiMatcher(entries: try EmojiCatalog.loadBundled())
        let results = matcher.match(query: "rocket").map(\.entry.emoji)
        XCTAssertEqual(results.first, "🚀")
        XCTAssertFalse(results.contains("🚗"), "no filler for an exact hit")
    }

    func testRenderableFilterDropsPlainPictographsButKeepsRealEmoji() throws {
        // The bundled catalog is the official RGI set, so the filter only has to drop stray pictographs.
        let strays = [
            EmojiEntry(emoji: "🛱", name: "oncoming fire engine", keywords: []),
            EmojiEntry(emoji: "🌢", name: "black droplet", keywords: [])
        ]
        let all = try EmojiCatalog.loadBundled() + strays
        let renderable = EmojiCatalog.renderable(all)

        XCTAssertLessThan(renderable.count, all.count)
        XCTAssertGreaterThan(renderable.count, 1000)
        let emojis = Set(renderable.map(\.emoji))
        for kept in ["🔥", "🍕", "❤️", "🚀", "☕", "👍", "🎉", "🐛", "✅"] {
            XCTAssertTrue(emojis.contains(kept), "\(kept) must survive the filter")
        }
        XCTAssertFalse(emojis.contains("🛱"), "🛱 has no emoji glyph")
        XCTAssertFalse(emojis.contains("🌢"), "🌢 has no emoji glyph")
        XCTAssertTrue(renderable.allSatisfy(\.isRenderableEmoji))
    }
}
