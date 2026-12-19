import Foundation

public struct EmojiMatch: Sendable, Hashable, Identifiable {
    public var id: String { entry.emoji }
    public let entry: EmojiEntry
    public let score: Double

    public init(entry: EmojiEntry, score: Double) {
        self.entry = entry
        self.score = score
    }
}

/// Ranks emoji against a typed word.
///
/// Score bands (higher wins):
/// - exact name or keyword ........ 100
/// - exact alias ..................  94
/// - prefix of name/keyword/alias .  75...88
/// - word-boundary / substring ....  62...72
/// - fuzzy (typo or abbreviation) .  35...58
///
/// Weak tiers (mid-word substring, fuzzy) are dropped as soon as any exact or prefix match exists,
/// so a good hit is never padded with look-alikes (`rocket` → just 🚀, not pocket/cricket/bucket);
/// they only appear when nothing better matched (`hart` still finds heart).
///
/// A bounded usage boost (`<= UsageSnapshot.maxBoost`) is added on top. Ties break by
/// `popularity` (desc) and then `name` (asc). Entries that match nothing are never returned.
public struct EmojiMatcher: Sendable {
    public let entries: [EmojiEntry]
    private let prepared: [Prepared]
    /// Single-word names, keywords and aliases → the entries they name exactly (for `liveSuggestions`).
    private let exactIndex: [String: [ExactHit]]
    /// Multi-word names, keywords and aliases (`"green heart"`, `"ice cream"`) → the entries they name exactly.
    private let phraseIndex: [String: [ExactHit]]

    private struct ExactHit: Sendable {
        let index: Int
        let base: Double
        /// `true` when the word is one of the entry's hand-picked aliases (rather than just a loose CLDR keyword).
        let isAlias: Bool
    }

    public init(entries: [EmojiEntry]) {
        self.entries = entries
        let prepared = entries.map(Prepared.init)
        self.prepared = prepared

        var exactIndex: [String: [ExactHit]] = [:]
        var phraseIndex: [String: [ExactHit]] = [:]
        for (index, candidate) in prepared.enumerated() {
            var best: [String: Double] = [:]
            for field in [candidate.name] + candidate.keywords {
                best[field] = 100
            }
            for field in candidate.aliases {
                best[field] = max(best[field] ?? 0, 94)
            }
            let aliasFields = Set(candidate.aliases)
            for (field, base) in best {
                let hit = ExactHit(index: index, base: base, isAlias: aliasFields.contains(field))
                if field.contains(" ") {
                    phraseIndex[field, default: []].append(hit)
                } else {
                    exactIndex[field, default: []].append(hit)
                }
            }
        }
        self.exactIndex = exactIndex
        self.phraseIndex = phraseIndex
    }

    /// Suggestions for the word (or two-word phrase) being typed, as shown automatically while typing.
    ///
    /// A **phrase** (`"green heart"`, `"thumbs up"`, `"ice cream"`) is specific enough that the single-word
    /// stop list does not apply, but it only matches when it genuinely names one emoji: its exact name, an exact
    /// keyword/alias, or (two words only) both words as separate tokens of the name or keywords. Filler words
    /// (`love`, `want`, `my`, …) never take part in that last rule, so `"love pizza"` is not a phrase and the
    /// caller falls back to `"pizza"`.
    ///
    /// Much stricter than `match`: the word needs 3+ characters, must not be a common prose word
    /// (`LiveSuggestionPolicy.stopWords`), and only an **exact** name, keyword or alias counts: no prefix,
    /// substring or fuzzy hits. An emoji must also be reasonably popular, unless the word is its exact name.
    ///
    /// With a `skinTone`, tone-capable results come back in that tone (👍 → 👍🏾); everything else is unchanged.
    public func liveSuggestions(
        for word: String,
        usage: UsageSnapshot = UsageSnapshot(),
        limit: Int = 8,
        now: Date = Date(),
        skinTone: SkinTone = .none
    ) -> [EmojiMatch] {
        guard limit > 0 else { return [] }
        let words = Self.words(in: word)
        if words.count >= 2 {
            return Self.toned(phraseSuggestions(for: words, usage: usage, limit: limit, now: now), skinTone)
        }
        guard words.count == 1, let query = words.first,
              query.count >= LiveSuggestionPolicy.minimumWordLength,
              !LiveSuggestionPolicy.stopWords.contains(query) else { return [] }

        let matches = liveSingleWordMatches(for: query, usage: usage, now: now)
        if !matches.isEmpty {
            return Self.toned(Array(matches.prefix(limit)), skinTone)
        }

        // Fall back to singular forms for simple English plurals (`pizzas` → `pizza`, `cherries` → `cherry`, `flags` → `flag`).
        for singular in Self.singularCandidates(for: query) {
            guard singular.count >= LiveSuggestionPolicy.minimumWordLength,
                  !LiveSuggestionPolicy.stopWords.contains(singular) else { continue }
            let singularMatches = liveSingleWordMatches(for: singular, usage: usage, now: now)
            if !singularMatches.isEmpty {
                return Self.toned(Array(singularMatches.prefix(limit)), skinTone)
            }
        }
        return []
    }

    private func liveSingleWordMatches(for query: String, usage: UsageSnapshot, now: Date) -> [EmojiMatch] {
        guard let hits = exactIndex[query] else { return [] }
        return hits.compactMap { hit -> (match: EmojiMatch, tieBreak: Int)? in
            let candidate = prepared[hit.index]
            let isExactName = candidate.name == query
            guard candidate.entry.popularity >= LiveSuggestionPolicy.minimumPopularity || isExactName else {
                return nil
            }
            let startsName = candidate.name.hasPrefix(query + " ")
            let scoreBonus = isExactName ? 10.0 : 0.0
            let tieBonus = isExactName ? 16 : (startsName ? 6 : (hit.isAlias ? 2 : 0))
            let match = EmojiMatch(
                entry: candidate.entry,
                score: hit.base + scoreBonus + usageBoost(for: candidate.entry, usage: usage, now: now)
            )
            return (match, candidate.entry.popularity + tieBonus)
        }
        .sorted {
            if $0.match.score != $1.match.score { return $0.match.score > $1.match.score }
            if $0.tieBreak != $1.tieBreak { return $0.tieBreak > $1.tieBreak }
            if $0.match.entry.name.count != $1.match.entry.name.count { return $0.match.entry.name.count < $1.match.entry.name.count }
            return $0.match.entry.name < $1.match.entry.name
        }
        .map(\.match)
    }

    private static func singularCandidates(for word: String) -> [String] {
        guard word.count >= 4, word.hasSuffix("s"), !word.hasSuffix("ss") else { return [] }
        var candidates: [String] = []
        if word.count >= 5, word.hasSuffix("ies") {
            candidates.append(String(word.dropLast(3)) + "y")
        }
        if word.count >= 5, word.hasSuffix("es") {
            candidates.append(String(word.dropLast(2)))
        }
        candidates.append(String(word.dropLast()))
        return candidates
    }

    private func phraseSuggestions(for words: [String], usage: UsageSnapshot, limit: Int, now: Date) -> [EmojiMatch] {
        let direct = phraseSuggestionsDirect(for: words, usage: usage, limit: limit, now: now)
        if !direct.isEmpty { return direct }
        if let last = words.last {
            for singular in Self.singularCandidates(for: last) {
                var alt = words
                alt[alt.count - 1] = singular
                let hits = phraseSuggestionsDirect(for: alt, usage: usage, limit: limit, now: now)
                if !hits.isEmpty { return hits }
            }
        }
        return []
    }

    private func phraseSuggestionsDirect(for words: [String], usage: UsageSnapshot, limit: Int, now: Date) -> [EmojiMatch] {
        let phrase = words.joined(separator: " ")
        var scores: [Int: Double] = [:]

        // 1 + 2. Exact name, keyword (100) or alias (94).
        for hit in phraseIndex[phrase] ?? [] {
            let candidate = prepared[hit.index]
            guard candidate.entry.popularity >= LiveSuggestionPolicy.minimumPopularity || candidate.name == phrase else {
                continue
            }
            scores[hit.index] = hit.base
        }

        // 3. Both words are separate exact tokens of the name or keywords (`"heart green"`), but never when one
        //    of them is filler: `"love heart"` must not swallow `love`.
        if words.count == 2, words[0] != words[1], words.allSatisfy({ $0.count >= 2 && !LiveSuggestionPolicy.phraseFillerWords.contains($0) }) {
            for (index, candidate) in prepared.enumerated() where scores[index] == nil {
                guard candidate.entry.popularity >= LiveSuggestionPolicy.minimumPopularity,
                      candidate.contentTokens.contains(words[0]),
                      candidate.contentTokens.contains(words[1]) else { continue }
                scores[index] = 80
            }
        }

        let matches = scores.map { index, base in
            let entry = prepared[index].entry
            return EmojiMatch(entry: entry, score: base + usageBoost(for: entry, usage: usage, now: now))
        }
        .sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.entry.popularity != $1.entry.popularity { return $0.entry.popularity > $1.entry.popularity }
            return $0.entry.name < $1.entry.name
        }
        return Array(matches.prefix(limit))
    }

    /// Ranked matches for a typed query (the explicit ⌃⇧E search).
    ///
    /// `skinTone` is applied to every tone-capable result. A query that *starts or ends* with a tone word
    /// (`"dark wave"`, `"light thumbs"`, `"medium clap"`, `"brown hand"`) overrides it for that search, unless the
    /// full query already names an emoji exactly (`"light bulb"`, `"brown heart"`) or nothing tone-capable remains
    /// once the tone word is removed (`"dark moon"`).
    public func match(
        query: String,
        usage: UsageSnapshot = UsageSnapshot(),
        limit: Int = 9,
        now: Date = Date(),
        skinTone: SkinTone = .none
    ) -> [EmojiMatch] {
        guard limit > 0 else { return [] }
        let words = Self.words(in: query)
        guard !words.isEmpty else { return [] }

        let ranked = rank(words: words, usage: usage, limit: limit, now: now)
        if words.count >= 2,
           !ranked.hasExactMatch,
           let (tone, rest) = Self.splitSkinTone(from: words) {
            let stripped = rank(words: rest, usage: usage, limit: Int.max, now: now)
            let capable = stripped.matches.filter { $0.entry.skinTones.count == 5 }
            if !capable.isEmpty {
                return Self.toned(Array(capable.prefix(limit)), tone)
            }
        }
        return Self.toned(ranked.matches, skinTone)
    }

    private func rank(
        words: [String],
        usage: UsageSnapshot,
        limit: Int,
        now: Date
    ) -> (matches: [EmojiMatch], hasExactMatch: Bool) {
        let normalized = words.joined(separator: " ")

        var scored: [(candidate: Prepared, base: Double, tier: Tier)] = []
        for candidate in prepared {
            guard let (base, tier) = Self.baseScore(of: candidate, query: normalized, queryWords: words) else { continue }
            scored.append((candidate, base, tier))
        }

        let hasExactMatch = scored.contains { $0.tier == .exact }
        let hasStrongMatch = hasExactMatch || scored.contains { $0.tier == .prefix }
        let ranked = scored.compactMap { item -> (match: EmojiMatch, tieBreak: Int)? in
            if hasStrongMatch, item.tier == .substring || item.tier == .fuzzy { return nil }
            let score = item.base + usageBoost(for: item.candidate.entry, usage: usage, now: now)
            // Among equal scores an emoji *named* by the query (`church` → ⛪, not 👼 "baby angel" with a `church` keyword)
            // edges out one that merely lists it as a keyword.
            let namedBonus = item.tier == .exact && item.candidate.name == normalized ? 10 : 0
            return (EmojiMatch(entry: item.candidate.entry, score: score), item.candidate.entry.popularity + namedBonus)
        }
        .sorted {
            if $0.match.score != $1.match.score { return $0.match.score > $1.match.score }
            if $0.tieBreak != $1.tieBreak { return $0.tieBreak > $1.tieBreak }
            // Shorter names are the plainer emoji (`raised fist` before `left-facing fist`).
            if $0.match.entry.name.count != $1.match.entry.name.count { return $0.match.entry.name.count < $1.match.entry.name.count }
            return $0.match.entry.name < $1.match.entry.name
        }
        let matches = ranked.map(\.match)
        return (Array(matches.prefix(limit)), hasExactMatch)
    }

    // MARK: Skin tones & usage

    private static func toned(_ matches: [EmojiMatch], _ tone: SkinTone) -> [EmojiMatch] {
        guard tone != .none else { return matches }
        return matches.map { EmojiMatch(entry: $0.entry.applying(tone), score: $0.score) }
    }

    /// Picks the usage boost of the emoji or any of its tone variants, so 👍🏾 picks keep boosting 👍.
    private func usageBoost(for entry: EmojiEntry, usage: UsageSnapshot, now: Date) -> Double {
        guard !usage.records.isEmpty else { return 0 }
        var best = usage.recencyBoost(for: entry.emoji, now: now)
        for variant in entry.skinTones {
            best = max(best, usage.recencyBoost(for: variant, now: now))
        }
        return best
    }

    /// Splits a leading or trailing tone word off a multi-word query: `["dark", "wave"]` → `(.dark, ["wave"])`.
    /// `medium light` / `medium-light`, `medium dark` / `medium-dark` and `brown` (= medium-dark) are understood,
    /// and a trailing `skin` / `tone` (`"dark skin wave"`) is dropped.
    private static func splitSkinTone(from words: [String]) -> (SkinTone, [String])? {
        func tone(at start: Int, in words: [String]) -> (SkinTone, Int)? {
            guard start < words.count else { return nil }
            let word = words[start]
            if word == "medium", start + 1 < words.count {
                if words[start + 1] == "light" { return (.mediumLight, 2) }
                if words[start + 1] == "dark" { return (.mediumDark, 2) }
            }
            switch word {
            case "light": return (.light, 1)
            case "medium": return (.medium, 1)
            case "dark": return (.dark, 1)
            case "brown": return (.mediumDark, 1)
            default: return nil
            }
        }
        let filler: Set<String> = ["skin", "tone", "toned", "skintone"]

        if let (found, length) = tone(at: 0, in: words) {
            let rest = Array(words.dropFirst(length)).filter { !filler.contains($0) }
            if !rest.isEmpty { return (found, rest) }
        }
        for length in [2, 1] where words.count > length {
            let start = words.count - length
            if let (found, used) = tone(at: start, in: words), used == length {
                let rest = Array(words.prefix(start)).filter { !filler.contains($0) }
                if !rest.isEmpty { return (found, rest) }
            }
        }
        return nil
    }

    private enum Tier { case exact, prefix, boundary, substring, fuzzy }

    // MARK: Normalisation

    /// Lowercased, diacritic-free alphanumeric words (`"Café-au-lait"` → `["cafe", "au", "lait"]`).
    static func words(in text: String) -> [String] {
        text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private struct Prepared: Sendable {
        let entry: EmojiEntry
        let name: String
        let keywords: [String]
        let aliases: [String]
        /// Every distinct word of name + keywords + aliases.
        let vocabulary: [String]
        /// Every distinct word of name + keywords (no aliases): what an entry is *about*.
        let contentTokens: Set<String>

        init(entry: EmojiEntry) {
            self.entry = entry
            let normalize: (String) -> String = { EmojiMatcher.words(in: $0).joined(separator: " ") }
            name = normalize(entry.name)
            keywords = entry.keywords.map(normalize).filter { !$0.isEmpty }
            aliases = entry.aliases.map(normalize).filter { !$0.isEmpty }

            var seen = Set<String>()
            var vocabulary: [String] = []
            for field in [name] + keywords + aliases {
                for word in field.split(separator: " ").map(String.init) where seen.insert(word).inserted {
                    vocabulary.append(word)
                }
            }
            self.vocabulary = vocabulary
            contentTokens = Set(([name] + keywords).flatMap { $0.split(separator: " ").map(String.init) })
        }

        /// Name first, then keywords, then aliases.
        var fields: [String] { [name] + keywords + aliases }
    }

    // MARK: Scoring

    private static func baseScore(
        of candidate: Prepared,
        query: String,
        queryWords: [String]
    ) -> (score: Double, tier: Tier)? {
        // 1. Exact
        if candidate.name == query || candidate.keywords.contains(query) { return (100, .exact) }
        if candidate.aliases.contains(query) { return (94, .exact) }

        let fields = candidate.fields
        let queryLength = Double(query.count)

        // 2. Prefix of a whole field
        var best = 0.0
        for field in fields where field.hasPrefix(query) {
            best = max(best, 75 + 13 * min(1, queryLength / Double(field.count)))
        }
        if best > 0 { return (best, .prefix) }

        // 3. Word-boundary (62...72) or mid-word substring (62...68) inside a field
        var boundary = 0.0
        var substring = 0.0
        for field in fields {
            guard let range = field.range(of: query) else { continue }
            let ratio = min(1, queryLength / Double(field.count))
            let atWordStart = range.lowerBound == field.startIndex
                || field[field.index(before: range.lowerBound)] == " "
            if atWordStart {
                boundary = max(boundary, 62 + 10 * ratio)
            } else {
                substring = max(substring, 62 + 6 * ratio)
            }
        }

        // 3b. Multi-word query: every query word sits inside some word of the entry.
        if queryWords.count > 1,
           queryWords.allSatisfy({ queryWord in candidate.vocabulary.contains { $0.contains(queryWord) } }) {
            let ratio = min(1, queryLength / Double(max(candidate.name.count, 1)))
            boundary = max(boundary, 62 + 8 * ratio)
        }

        if boundary > 0 { return (boundary, .boundary) }
        if substring > 0 { return (substring, .substring) }

        // 4. Fuzzy: only for single, reasonably long words, so short or odd input never matches at random.
        guard queryWords.count == 1, let fuzzy = fuzzyScore(query: query, vocabulary: candidate.vocabulary) else {
            return nil
        }
        return (fuzzy, .fuzzy)
    }

    /// Tolerates typos (Levenshtein ≤ 1 for 3–5 letters, ≤ 2 for 6+) and abbreviations
    /// (ordered subsequence covering ≥ 60% of a word that starts with the same letter).
    private static func fuzzyScore(query: String, vocabulary: [String]) -> Double? {
        let queryChars = Array(query)
        let queryLength = queryChars.count
        guard queryLength >= 3 else { return nil }

        let maxDistance = queryLength >= 6 ? 2 : 1
        var best: Double?

        func consider(_ score: Double) {
            if score > (best ?? 0) { best = score }
        }

        for word in vocabulary {
            let wordChars = Array(word)
            guard wordChars.count >= 3 else { continue }

            // Short queries must at least agree on the first letter; this removes most coincidences.
            if queryLength == 3, wordChars.first != queryChars.first { continue }

            // Typo against the whole word.
            if abs(wordChars.count - queryLength) <= maxDistance {
                let distance = levenshtein(queryChars, wordChars)
                if distance <= maxDistance {
                    consider(35 + 23 * (1 - Double(distance) / Double(max(queryLength, wordChars.count))))
                }
            }

            // Typo while typing: the query is close to the *start* of a longer word.
            if queryLength >= 4, wordChars.count > queryLength {
                let distance = levenshtein(queryChars, Array(wordChars.prefix(queryLength)))
                if distance <= 1 {
                    consider(35 + 14 * (1 - Double(distance) / Double(queryLength)))
                }
            }

            // Abbreviation ("pzza" → pizza).
            if wordChars.first == queryChars.first,
               wordChars.count >= queryLength,
               isSubsequence(queryChars, of: wordChars) {
                let coverage = Double(queryLength) / Double(wordChars.count)
                if coverage >= 0.6 {
                    consider(35 + 20 * coverage)
                }
            }
        }
        return best
    }

    private static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        a.levenshteinDistance(to: b)
    }

    private static func isSubsequence(_ needle: [Character], of haystack: [Character]) -> Bool {
        var index = haystack.startIndex
        for character in needle {
            while index < haystack.endIndex, haystack[index] != character {
                index = haystack.index(after: index)
            }
            if index == haystack.endIndex { return false }
            index = haystack.index(after: index)
        }
        return true
    }
}

extension Array where Element == Character {
    /// Classic Levenshtein edit distance using two rolling rows.
    func levenshteinDistance(to other: [Character]) -> Int {
        if isEmpty { return other.count }
        if other.isEmpty { return count }

        var previous = [Int](0...other.count)
        var current = [Int](repeating: 0, count: other.count + 1)

        for i in 1...count {
            current[0] = i
            for j in 1...other.count {
                if self[i - 1] == other[j - 1] {
                    current[j] = previous[j - 1]
                } else {
                    current[j] = Swift.min(
                        previous[j] + 1,      // deletion
                        current[j - 1] + 1,   // insertion
                        previous[j - 1] + 1   // substitution
                    )
                }
            }
            swap(&previous, &current)
        }
        return previous[other.count]
    }
}

extension String {
    func levenshteinDistance(to other: String) -> Int {
        Array(self).levenshteinDistance(to: Array(other))
    }
}
