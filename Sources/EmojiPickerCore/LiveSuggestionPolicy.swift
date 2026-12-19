import Foundation

/// Rules for *automatic* (as-you-type) suggestions. They are deliberately much stricter than the explicit
/// ⌃⇧E search: a bar that pops up while you write ordinary sentences would be noise, not help.
public enum LiveSuggestionPolicy {
    /// Words shorter than this never trigger a suggestion (`no`, `ok`, `hi`, `to`, `in`, `go`, …).
    public static let minimumWordLength = 3

    /// Emoji below this popularity only show up live when the typed word is their exact name.
    public static let minimumPopularity = 40

    /// Popularity from which an emoji counts as hand-tuned (curated slang weights are 70–100; the automatic
    /// Unicode/CLDR entries sit below).
    public static let curatedPopularity = 70

    /// Pure English grammar / glue words that should never pop up an emoji bar while writing prose.
    /// Real emoji concepts (e.g. `free`, `new`, `man`, `woman`, `hand`, `building`, `red`, `key`, `stop`, `time`)
    /// are intentionally NOT blocked here so typing any recognizable emoji word works like an iPhone keyboard.
    public static let stopWords: Set<String> = [
        // articles, pronouns, conjunctions, prepositions, auxiliaries, common glue words
        "the", "and", "for", "are", "but", "not", "you", "all", "can", "had", "her", "was", "our", "out",
        "now", "way", "may", "how", "get", "has", "him", "his", "see", "did", "let", "put", "say", "she",
        "too", "use", "set", "try", "ask", "own", "who", "why", "its", "any", "few", "yet", "got", "off",
        "per", "via", "nor", "etc",
        "from", "have", "this", "that", "with", "they", "will", "your", "said", "each", "them", "then",
        "more", "some", "than", "into", "only", "over", "such", "also", "been", "were", "much", "even",
        "both", "still", "every", "after", "before", "about", "could", "would", "should", "there", "where",
        "which", "their", "other", "being", "just", "very", "when", "what", "same", "well", "here", "most",
        "make", "made", "know", "take", "come", "want", "give", "does", "tell", "keep", "need", "feel",
        "seem", "like", "good", "sure", "really", "actually", "maybe", "probably", "already", "always",
        "never", "often", "sometimes", "usually", "again", "because", "while", "through", "between",
        "during", "without", "however", "although", "within", "since", "until", "once", "above", "below",
        "under", "thing", "things", "something", "anything", "nothing", "everything", "someone", "anyone",
        "everyone", "look", "back", "next", "last", "part", "find", "plan", "work",
        // abstract prose words that happen to appear as incidental CLDR keywords (`order` → 🦁, `simple` → 🏡, `range` → 🏌️)
        "day", "yes", "quick", "order", "simple", "address", "range", "style", "name", "line", "type",
        "block", "entry", "level", "second"
    ]

    /// Words that never count as one half of a two-word phrase matched by token (`love heart`, `want pizza`).
    /// Phrases that are an emoji's exact name or keyword (`green heart`) are unaffected.
    public static let phraseFillerWords: Set<String> = [
        "the", "my", "a", "an", "is", "i", "to", "of", "in", "for", "and", "with", "on", "at", "so", "very",
        "really", "like", "want", "love", "need", "good", "big", "new",
        "it", "be", "we", "you", "he", "she", "they", "are", "was", "am", "do", "did", "has", "have", "that",
        "this", "just", "some", "get", "got", "eat", "ate", "make", "made", "wanna", "gonna"
    ]
}
