namespace EmojiPicker.Core;

/// <summary>
/// Rules for automatic (as-you-type) suggestions. Deliberately much stricter than the explicit Ctrl+Shift+E search:
/// a bar that pops up while you write ordinary sentences would be noise, not help.
/// </summary>
public static class LiveSuggestionPolicy
{
    /// <summary>Words shorter than this never trigger a suggestion (no, ok, hi, to, in, go, …).</summary>
    public const int MinimumWordLength = 3;

    /// <summary>Emoji below this popularity only show up live when the typed word is their exact name.</summary>
    public const int MinimumPopularity = 40;

    /// <summary>Popularity from which an emoji counts as hand-tuned.</summary>
    public const int CuratedPopularity = 70;

    /// <summary>Pure English grammar / glue words that should never pop up an emoji bar while writing prose.</summary>
    public static readonly IReadOnlySet<string> StopWords = new HashSet<string>
    {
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
        // abstract prose words that happen to appear as incidental CLDR keywords
        "day", "yes", "quick", "order", "simple", "address", "range", "style", "name", "line", "type",
        "block", "entry", "level", "second",
    };

    /// <summary>Words that never count as one half of a two-word phrase matched by token (love heart, want pizza).</summary>
    public static readonly IReadOnlySet<string> PhraseFillerWords = new HashSet<string>
    {
        "the", "my", "a", "an", "is", "i", "to", "of", "in", "for", "and", "with", "on", "at", "so", "very",
        "really", "like", "want", "love", "need", "good", "big", "new",
        "it", "be", "we", "you", "he", "she", "they", "are", "was", "am", "do", "did", "has", "have", "that",
        "this", "just", "some", "get", "got", "eat", "ate", "make", "made", "wanna", "gonna",
    };
}
