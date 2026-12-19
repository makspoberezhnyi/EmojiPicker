import XCTest
@testable import EmojiPickerCore

/// The complete Unicode + CLDR catalog: size, flags, buildings, hands, letters, skin tones and quiet prose.
final class FullCatalogTests: XCTestCase {
    /// Decoding 1,900 entries once is plenty for the whole class.
    private static let loaded: (all: [EmojiEntry], renderable: [EmojiEntry], matcher: EmojiMatcher) = {
        let all = (try? EmojiCatalog.loadBundled()) ?? []
        let renderable = EmojiCatalog.renderable(all)
        return (all, renderable, EmojiMatcher(entries: renderable))
    }()

    private var matcher: EmojiMatcher { Self.loaded.matcher }

    private func search(_ query: String, limit: Int = 12) -> [String] {
        matcher.match(query: query, limit: limit).map(\.entry.emoji)
    }

    private func live(_ word: String) -> [String] {
        matcher.liveSuggestions(for: word).map(\.entry.emoji)
    }

    // MARK: Size & renderability

    func testBundledCatalogIsTheFullRGISet() {
        let renderable = Self.loaded.renderable
        XCTAssertGreaterThanOrEqual(renderable.count, 1_700)
        // The Unicode data comes from the OS: older macOS releases don't know the newest emoji yet (and can't draw
        // them either), so a handful being filtered out there is correct. Current macOS must keep every one.
        let missing = Self.loaded.all.count - renderable.count
        if #available(macOS 26, *) {
            XCTAssertEqual(missing, 0, "every official emoji must pass the renderable filter")
        } else {
            XCTAssertLessThanOrEqual(missing, 30, "only the newest emoji may be unknown to an older macOS")
        }
        XCTAssertEqual(Set(renderable.map(\.emoji)).count, renderable.count, "no duplicates")

        let toneCapable = renderable.filter { !$0.skinTones.isEmpty }
        XCTAssertGreaterThanOrEqual(toneCapable.count, 130)
        XCTAssertTrue(toneCapable.allSatisfy { $0.skinTones.count == 5 })
        XCTAssertGreaterThanOrEqual(renderable.count + toneCapable.count * 5, 2_500)
    }

    func testEveryCountryFlagIsRenderableAndSearchable() {
        let regional: ClosedRange<UInt32> = 0x1F1E6...0x1F1FF
        let flags = Self.loaded.renderable.filter { entry in
            let scalars = entry.emoji.unicodeScalars
            return scalars.count == 2 && scalars.allSatisfy { regional.contains($0.value) }
        }
        XCTAssertGreaterThanOrEqual(flags.count, 250)
        XCTAssertTrue(flags.allSatisfy(\.isRenderableEmoji))
        XCTAssertTrue(flags.allSatisfy { $0.keywords.contains("flag") })
    }

    func testRegionalIndicatorPairsAreRenderableButLoneIndicatorsAreNot() {
        func entry(_ emoji: String) -> EmojiEntry { EmojiEntry(emoji: emoji, name: "x", keywords: []) }
        XCTAssertTrue(entry("🇺🇸").isRenderableEmoji)
        XCTAssertTrue(entry("🇺🇦").isRenderableEmoji)
        XCTAssertTrue(entry("🏴󠁧󠁢󠁥󠁮󠁧󠁿").isRenderableEmoji)
        XCTAssertTrue(entry("🏳️‍🌈").isRenderableEmoji)
        XCTAssertTrue(entry("1️⃣").isRenderableEmoji)
        XCTAssertFalse(entry("🛱").isRenderableEmoji)
        XCTAssertFalse(entry("").isRenderableEmoji)
    }

    func testDecodingStaysBackwardCompatibleWithoutSkinTones() throws {
        let json = #"{"emojis":[{"emoji":"🔥","name":"fire","keywords":["flame"]},{"emoji":"👍","name":"thumbs up","skinTones":["👍🏻","👍🏼","👍🏽","👍🏾","👍🏿"]}]}"#
        let entries = try EmojiCatalog.decode(from: Data(json.utf8))
        XCTAssertEqual(entries[0].skinTones, [])
        XCTAssertEqual(entries[0].popularity, 50)
        XCTAssertEqual(entries[1].skinTones.count, 5)
        XCTAssertEqual(EmojiEntry(emoji: "🔥", name: "fire", keywords: []).skinTones, [])
    }

    func testSkinToneVariantsFollowUnicodeFitzpatrickOrder() throws {
        let thumbs = try XCTUnwrap(Self.loaded.renderable.first { $0.emoji == "👍" })
        XCTAssertEqual(thumbs.skinTones, ["👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"])
        let tones: [UInt32] = [0x1F3FB, 0x1F3FC, 0x1F3FD, 0x1F3FE, 0x1F3FF]
        for entry in Self.loaded.renderable where !entry.skinTones.isEmpty {
            for (variant, tone) in zip(entry.skinTones, tones) {
                XCTAssertEqual(variant.unicodeScalars.filter { (0x1F3FB...0x1F3FF).contains($0.value) }.map(\.value), [tone], entry.emoji)
            }
        }
    }

    // MARK: Flags

    func testCountryFlagsAreFoundByName() {
        XCTAssertEqual(search("ukraine").first, "🇺🇦")
        XCTAssertEqual(search("usa").first, "🇺🇸")
        XCTAssertEqual(search("germany").first, "🇩🇪")
        XCTAssertEqual(search("poland").first, "🇵🇱")
        XCTAssertTrue(search("japan").contains("🇯🇵"))
        XCTAssertEqual(search("united kingdom").first, "🇬🇧")
    }

    func testFlagAliasesAndIsoCodes() {
        XCTAssertEqual(search("us").first, "🇺🇸")
        XCTAssertEqual(search("ua").first, "🇺🇦")
        XCTAssertEqual(search("de").first, "🇩🇪")
        XCTAssertEqual(search("pl").first, "🇵🇱")
        XCTAssertEqual(search("jp").first, "🇯🇵")
        for word in ["uk", "britain", "gb"] { XCTAssertEqual(search(word).first, "🇬🇧", word) }
        XCTAssertEqual(search("america").first, "🇺🇸")
        XCTAssertEqual(search("uae").first, "🇦🇪")
        XCTAssertEqual(search("eu").first, "🇪🇺")
        XCTAssertEqual(search("un").first, "🇺🇳")
        XCTAssertTrue(search("lgbt").contains("🏳️‍🌈"))
        XCTAssertTrue(search("pride").contains("🏳️‍🌈"))
        XCTAssertTrue(search("pirate").contains("🏴‍☠️"))
    }

    func testFlagKeywordFindsFlags() {
        let results = search("flag", limit: 40)
        XCTAssertGreaterThan(results.filter { $0.unicodeScalars.count == 2 }.count, 10)
        XCTAssertTrue(search("ukraine flag").contains("🇺🇦"))
    }

    // MARK: Buildings, hands, people, letters

    func testBuildings() {
        XCTAssertEqual(search("hospital").first, "🏥")
        XCTAssertEqual(search("castle").first, "🏰")
        XCTAssertEqual(search("office").first, "🏢")
        XCTAssertEqual(search("church").first, "⛪")
        XCTAssertEqual(search("school").first, "🏫")
        XCTAssertEqual(search("bank").first, "🏦")
        XCTAssertEqual(search("hotel").first, "🏨")
        XCTAssertTrue(search("house").contains("🏠"))
    }

    func testHandsAndFingers() {
        XCTAssertEqual(search("thumbs up").first, "👍")
        XCTAssertEqual(search("clap").first, "👏")
        XCTAssertEqual(search("wave").first, "👋")
        XCTAssertTrue(search("peace").contains("✌️"))
        XCTAssertEqual(search("crossed fingers").first, "🤞")
        XCTAssertEqual(search("middle finger").first, "🖕")
        XCTAssertTrue(search("fist").contains("✊"))
        XCTAssertTrue(search("ok").contains("👌"))
        XCTAssertTrue(search("pinch").contains("🤏"))
        XCTAssertFalse(search("pointing").isEmpty)
        XCTAssertTrue(search("finger").contains("☝️"))
        XCTAssertTrue(search("point").contains("👉"))
    }

    func testPeopleAndProfessions() {
        XCTAssertTrue(search("developer", limit: 12).contains("🧑‍💻"))
        XCTAssertTrue(search("doctor", limit: 12).contains("🧑‍⚕️"))
        XCTAssertTrue(search("chef", limit: 12).contains("🧑‍🍳"))
        XCTAssertTrue(search("artist", limit: 12).contains("🧑‍🎨"))
        XCTAssertEqual(search("ninja").first, "🥷")
        XCTAssertTrue(search("superhero").contains("🦸"))
        XCTAssertTrue(search("astronaut").contains("🧑‍🚀"))
    }

    func testLettersAndKeycaps() {
        XCTAssertEqual(search("letter a").first, "🅰️")
        XCTAssertEqual(search("letter b").first, "🅱️")
        XCTAssertEqual(search("ab").first, "🆎")
        XCTAssertEqual(search("letter o").first, "🅾️")
        XCTAssertEqual(search("abc").first, "🔤")
        XCTAssertTrue(search("uppercase").contains("🔠"))
        XCTAssertTrue(search("lowercase").contains("🔡"))
        XCTAssertEqual(search("sos").first, "🆘")
        XCTAssertEqual(search("parking").first, "🅿️")
        XCTAssertTrue(search("metro").contains("Ⓜ️"))
        XCTAssertEqual(search("info").first, "ℹ️")
        XCTAssertTrue(search("free").contains("🆓"))
        XCTAssertTrue(search("cool").contains("🆒"))
        XCTAssertTrue(search("new").contains("🆕"))
        XCTAssertTrue(search("up", limit: 60).contains("🆙"))
        XCTAssertEqual(search("zero").first, "0️⃣")
        XCTAssertEqual(search("nine").first, "9️⃣")
        XCTAssertEqual(search("number 7").first, "7️⃣")
        XCTAssertEqual(search("ten").first, "🔟")
        XCTAssertTrue(search("hash").contains("#️⃣"))
        XCTAssertTrue(search("asterisk").contains("*️⃣"))
    }

    func testLiveSuggestionsIncludeSOSAndButtons() {
        XCTAssertEqual(live("sos").first, "🆘")
        XCTAssertTrue(live("sos").contains("🚨"))
        XCTAssertEqual(live("free").first, "🆓")
        XCTAssertEqual(live("new").first, "🆕")
        XCTAssertEqual(live("parking").first, "🅿️")
        XCTAssertEqual(live("abc").first, "🔤")
        XCTAssertEqual(live("letter a").first, "🅰️")
        XCTAssertEqual(live("info").first, "ℹ️")
    }

    func testBroadEverydayWordsAndPluralsTriggerLive() {
        let words = [
            "free", "new", "man", "woman", "boy", "girl", "family", "people", "hand", "hands",
            "building", "buildings", "flag", "flags", "red", "green", "blue", "yellow", "black", "white",
            "soccer", "football", "guitar", "piano", "cheese", "salad", "pasta", "steak", "chocolate",
            "cocktail", "sheep", "sword", "plug", "truck", "boat", "scooter", "island", "bridge",
            "statue", "temple", "store", "speaker", "mute", "recycle",
            "pizzas", "dogs", "cats", "hearts", "stars", "flowers", "cherries", "strawberries", "butterflies"
        ]
        for word in words {
            XCTAssertFalse(live(word).isEmpty, "\(word) should suggest emoji live")
        }
        XCTAssertEqual(live("pizzas").first, "🍕")
        XCTAssertEqual(live("cherries").first, "🍒")
        XCTAssertEqual(live("soccer").first, "⚽")
        XCTAssertEqual(live("guitar").first, "🎸")
        XCTAssertEqual(live("chocolate").first, "🍫")
        XCTAssertEqual(live("green hearts").first, "💚")
    }

    // MARK: Skin tones

    func testApplyingASkinTone() throws {
        let entries = Self.loaded.renderable
        let thumbs = try XCTUnwrap(entries.first { $0.emoji == "👍" })
        let technologist = try XCTUnwrap(entries.first { $0.emoji == "👩‍💻" })
        let fire = try XCTUnwrap(entries.first { $0.emoji == "🔥" })

        XCTAssertEqual(thumbs.applying(.mediumDark).emoji, "👍🏾")
        XCTAssertEqual(technologist.applying(.mediumDark).emoji, "👩🏾‍💻")
        XCTAssertEqual(fire.applying(.mediumDark).emoji, "🔥")
        XCTAssertEqual(thumbs.applying(.none).emoji, "👍")
        for tone in SkinTone.allCases where tone != .none {
            XCTAssertEqual(thumbs.applying(tone).emoji, thumbs.skinTones[tone.rawValue - 1])
        }

        let incomplete = EmojiEntry(emoji: "👋", name: "wave", keywords: [], skinTones: ["👋🏻"])
        XCTAssertEqual(incomplete.applying(.dark), incomplete)
    }

    func testSkinToneEnumShape() {
        XCTAssertEqual(SkinTone.allCases.map(\.rawValue), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(SkinTone.allCases.map(\.swatch), ["👋", "🏻", "🏼", "🏽", "🏾", "🏿"])
        XCTAssertEqual(SkinTone.allCases.map(\.handSample), ["🖐️", "🖐🏻", "🖐🏼", "🖐🏽", "🖐🏾", "🖐🏿"])
    }

    func testPreferredToneAppliesToMatchesAndLiveSuggestions() {
        XCTAssertEqual(matcher.match(query: "thumbs up", skinTone: .dark).first?.entry.emoji, "👍🏿")
        XCTAssertEqual(matcher.match(query: "fire", skinTone: .dark).first?.entry.emoji, "🔥")
        XCTAssertEqual(matcher.liveSuggestions(for: "clap", skinTone: .light).first?.entry.emoji, "👏🏻")
        XCTAssertEqual(matcher.liveSuggestions(for: "clap").first?.entry.emoji, "👏")
        XCTAssertEqual(matcher.match(query: "thumbs up").first?.entry.emoji, "👍")
    }

    func testExplicitToneQueries() {
        XCTAssertEqual(search("dark wave").first, "👋🏿")
        XCTAssertEqual(search("light thumbs").first, "👍🏻")
        XCTAssertEqual(search("medium clap").first, "👏🏽")
        XCTAssertEqual(search("dark fist").first.map { ["✊🏿", "👊🏿"].contains($0) }, true)
        XCTAssertEqual(search("light pray").first, "🙏🏻")
        XCTAssertEqual(search("wave dark").first, "👋🏿")
        XCTAssertEqual(search("medium-light wave").first, "👋🏼")
        XCTAssertEqual(search("medium dark wave").first, "👋🏾")
        XCTAssertEqual(search("dark skin wave").first, "👋🏿")
        let brown = search("brown hand")
        XCTAssertFalse(brown.isEmpty)
        XCTAssertTrue(brown.allSatisfy { $0.unicodeScalars.contains { $0.value == 0x1F3FE } }, "brown → medium-dark: \(brown)")
        // An explicit tone beats the saved preference.
        XCTAssertEqual(matcher.match(query: "dark wave", skinTone: .light).first?.entry.emoji, "👋🏿")
    }

    func testToneWordsNeverHijackRealNames() {
        XCTAssertEqual(search("light bulb").first, "💡")
        XCTAssertEqual(search("black cat").first, "🐈‍⬛")
        XCTAssertEqual(search("black heart").first, "🖤")
        XCTAssertEqual(search("white heart").first, "🤍")
        XCTAssertEqual(search("brown heart").first, "🤎")
        XCTAssertFalse(search("dark moon").isEmpty)
        XCTAssertTrue(search("dark moon").allSatisfy { !$0.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) } })
    }

    func testUsageOfAToneVariantStillBoostsTheBaseEmoji() {
        let now = Date()
        let usage = UsageSnapshot(records: ["🤝🏾": UsageRecord(count: 8, lastUsed: now)])
        let boosted = matcher.match(query: "deal", usage: usage, now: now)
        let plain = matcher.match(query: "deal", now: now)
        XCTAssertEqual(boosted.first?.entry.emoji, "🤝")
        XCTAssertGreaterThan(boosted.first?.score ?? 0, plain.first(where: { $0.entry.emoji == "🤝" })?.score ?? .infinity)
    }

    // MARK: Live mode stays quiet on prose

    func testWordsThatShouldTriggerLive() {
        for word in [
            "ukraine", "usa", "germany", "hospital", "castle", "office", "church", "school", "fingers", "wave", "clap",
            "fire", "pizza", "rocket", "astronaut", "ninja", "doctor", "japan", "poland", "france"
        ] {
            XCTAssertFalse(live(word).isEmpty, "\(word) should suggest something live")
        }
        XCTAssertEqual(live("ukraine"), ["🇺🇦"])
        XCTAssertEqual(live("usa").first, "🇺🇸")
        XCTAssertEqual(live("wave").first, "👋")
        XCTAssertEqual(live("ninja"), ["🥷"])
        XCTAssertTrue(live("thumbs up").contains("👍"))
        XCTAssertTrue(live("green heart").contains("💚"))
    }

    func testTwoLetterCodesNeverTriggerLiveButStillSearch() {
        for code in ["us", "in", "it", "at", "to", "no", "is", "by", "do", "go", "me", "my", "so", "as", "be", "am", "id", "de", "fr", "es", "pl", "ua"] {
            XCTAssertTrue(live(code).isEmpty, "\(code) must not trigger live suggestions")
        }
        XCTAssertEqual(search("us").first, "🇺🇸")
        XCTAssertEqual(search("ua").first, "🇺🇦")
    }

    func testAbstractClutterWordsStayQuietInProse() {
        for word in [
            "name", "line", "type", "block", "entry", "order", "style", "level", "simple", "address",
            "second", "range", "day", "quick"
        ] {
            XCTAssertTrue(live(word).isEmpty, "\(word) must not pop up while writing prose, got \(live(word))")
        }
    }

    func testOrdinaryEnglishGlueSentencesStayQuiet() {
        let sentences = [
            "the quick plan is that we can make sure they have something to look at",
            "it was a very good thing for us and everyone else",
            "she said that they would probably come back after the next part"
        ]
        for sentence in sentences {
            let words = sentence.split(separator: " ").map(String.init)
            let noisyWords = words.filter { !matcher.liveSuggestions(for: $0).isEmpty }
            let noisyPairs = zip(words, words.dropFirst()).map { "\($0) \($1)" }
                .filter { !matcher.liveSuggestions(for: $0).isEmpty }
            XCTAssertTrue(noisyWords.isEmpty, "\(sentence): \(noisyWords)")
            XCTAssertTrue(noisyPairs.isEmpty, "\(sentence): \(noisyPairs)")
        }
    }
}
