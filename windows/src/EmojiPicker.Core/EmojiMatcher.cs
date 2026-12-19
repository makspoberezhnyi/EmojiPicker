using System.Globalization;
using System.Text;

namespace EmojiPicker.Core;

public sealed record EmojiMatch(EmojiEntry Entry, double Score);

/// <summary>
/// Ranks emoji against a typed word. A one-to-one port of the macOS <c>EmojiMatcher</c>.
///
/// Score bands (higher wins):
/// exact name or keyword 100 · exact alias 94 · prefix 75…88 · word-boundary / substring 62…72 · fuzzy 35…58.
///
/// Weak tiers (mid-word substring, fuzzy) are dropped as soon as any exact or prefix match exists, so a good hit is
/// never padded with look-alikes; they only appear when nothing better matched (<c>hart</c> still finds heart).
/// A bounded usage boost is added on top. Ties break by popularity (desc) and then name (asc).
/// </summary>
public sealed class EmojiMatcher
{
    public IReadOnlyList<EmojiEntry> Entries { get; }
    private readonly Prepared[] _prepared;
    /// <summary>Single-word names, keywords and aliases → the entries they name exactly.</summary>
    private readonly Dictionary<string, List<ExactHit>> _exactIndex = new();
    /// <summary>Multi-word names, keywords and aliases (green heart, ice cream) → the entries they name exactly.</summary>
    private readonly Dictionary<string, List<ExactHit>> _phraseIndex = new();

    private readonly record struct ExactHit(int Index, double Base, bool IsAlias);

    private enum Tier { Exact, Prefix, Boundary, Substring, Fuzzy }

    public EmojiMatcher(IReadOnlyList<EmojiEntry> entries)
    {
        Entries = entries;
        _prepared = entries.Select(e => new Prepared(e)).ToArray();

        for (var index = 0; index < _prepared.Length; index++)
        {
            var candidate = _prepared[index];
            var best = new Dictionary<string, double>();
            foreach (var field in candidate.Keywords.Prepend(candidate.Name)) best[field] = 100;
            foreach (var field in candidate.Aliases) best[field] = Math.Max(best.GetValueOrDefault(field), 94);
            var aliasFields = candidate.Aliases.ToHashSet();
            foreach (var (field, score) in best)
            {
                var hit = new ExactHit(index, score, aliasFields.Contains(field));
                var target = field.Contains(' ') ? _phraseIndex : _exactIndex;
                if (!target.TryGetValue(field, out var list)) target[field] = list = new List<ExactHit>();
                list.Add(hit);
            }
        }
    }

    // MARK: Live suggestions

    /// <summary>
    /// Suggestions for the word (or two-word phrase) being typed, as shown automatically while typing.
    /// Much stricter than <see cref="Match"/>: 3+ characters, not a common prose word, and only an exact name,
    /// keyword or alias counts. A phrase (green heart, thumbs up) also matches when both words are separate tokens
    /// of one emoji's name or keywords, unless one of them is filler (love pizza is not a phrase).
    /// With a skin tone, tone-capable results come back in that tone.
    /// </summary>
    public List<EmojiMatch> LiveSuggestions(
        string word,
        UsageSnapshot? usage = null,
        int limit = 8,
        DateTimeOffset? now = null,
        SkinTone skinTone = SkinTone.None)
    {
        if (limit <= 0) return [];
        usage ??= UsageSnapshot.Empty;
        var at = now ?? DateTimeOffset.UtcNow;
        var words = Words(word);
        if (words.Count >= 2) return Toned(PhraseSuggestions(words, usage, limit, at), skinTone);
        if (words.Count != 1) return [];
        var query = words[0];
        if (query.Length < LiveSuggestionPolicy.MinimumWordLength || LiveSuggestionPolicy.StopWords.Contains(query)) return [];

        var matches = LiveSingleWordMatches(query, usage, at);
        if (matches.Count > 0) return Toned(matches.Take(limit).ToList(), skinTone);

        // Fall back to singular forms for simple English plurals (pizzas → pizza, cherries → cherry, flags → flag).
        foreach (var singular in SingularCandidates(query))
        {
            if (singular.Length < LiveSuggestionPolicy.MinimumWordLength || LiveSuggestionPolicy.StopWords.Contains(singular)) continue;
            var singularMatches = LiveSingleWordMatches(singular, usage, at);
            if (singularMatches.Count > 0) return Toned(singularMatches.Take(limit).ToList(), skinTone);
        }
        return [];
    }

    private List<EmojiMatch> LiveSingleWordMatches(string query, UsageSnapshot usage, DateTimeOffset now)
    {
        if (!_exactIndex.TryGetValue(query, out var hits)) return [];
        var scored = new List<(EmojiMatch Match, int TieBreak)>();
        foreach (var hit in hits)
        {
            var candidate = _prepared[hit.Index];
            var isExactName = candidate.Name == query;
            if (candidate.Entry.Popularity < LiveSuggestionPolicy.MinimumPopularity && !isExactName) continue;
            var startsName = candidate.Name.StartsWith(query + " ", StringComparison.Ordinal);
            var scoreBonus = isExactName ? 10.0 : 0.0;
            var tieBonus = isExactName ? 16 : startsName ? 6 : hit.IsAlias ? 2 : 0;
            var match = new EmojiMatch(candidate.Entry, hit.Base + scoreBonus + UsageBoost(candidate.Entry, usage, now));
            scored.Add((match, candidate.Entry.Popularity + tieBonus));
        }
        return scored
            .OrderByDescending(s => s.Match.Score)
            .ThenByDescending(s => s.TieBreak)
            .ThenBy(s => s.Match.Entry.Name.Length)
            .ThenBy(s => s.Match.Entry.Name, StringComparer.Ordinal)
            .Select(s => s.Match)
            .ToList();
    }

    private static List<string> SingularCandidates(string word)
    {
        if (word.Length < 4 || !word.EndsWith('s') || word.EndsWith("ss", StringComparison.Ordinal)) return [];
        var candidates = new List<string>();
        if (word.Length >= 5 && word.EndsWith("ies", StringComparison.Ordinal)) candidates.Add(word[..^3] + "y");
        if (word.Length >= 5 && word.EndsWith("es", StringComparison.Ordinal)) candidates.Add(word[..^2]);
        candidates.Add(word[..^1]);
        return candidates;
    }

    private List<EmojiMatch> PhraseSuggestions(List<string> words, UsageSnapshot usage, int limit, DateTimeOffset now)
    {
        var direct = PhraseSuggestionsDirect(words, usage, limit, now);
        if (direct.Count > 0) return direct;
        foreach (var singular in SingularCandidates(words[^1]))
        {
            var alt = new List<string>(words) { [words.Count - 1] = singular };
            var hits = PhraseSuggestionsDirect(alt, usage, limit, now);
            if (hits.Count > 0) return hits;
        }
        return [];
    }

    private List<EmojiMatch> PhraseSuggestionsDirect(List<string> words, UsageSnapshot usage, int limit, DateTimeOffset now)
    {
        var phrase = string.Join(' ', words);
        var scores = new Dictionary<int, double>();

        // 1 + 2. Exact name, keyword (100) or alias (94).
        if (_phraseIndex.TryGetValue(phrase, out var phraseHits))
        {
            foreach (var hit in phraseHits)
            {
                var candidate = _prepared[hit.Index];
                if (candidate.Entry.Popularity < LiveSuggestionPolicy.MinimumPopularity && candidate.Name != phrase) continue;
                scores[hit.Index] = hit.Base;
            }
        }

        // 3. Both words are separate exact tokens of the name or keywords (heart green), but never filler.
        if (words.Count == 2 && words[0] != words[1]
            && words.All(w => w.Length >= 2 && !LiveSuggestionPolicy.PhraseFillerWords.Contains(w)))
        {
            for (var index = 0; index < _prepared.Length; index++)
            {
                if (scores.ContainsKey(index)) continue;
                var candidate = _prepared[index];
                if (candidate.Entry.Popularity < LiveSuggestionPolicy.MinimumPopularity
                    || !candidate.ContentTokens.Contains(words[0])
                    || !candidate.ContentTokens.Contains(words[1])) continue;
                scores[index] = 80;
            }
        }

        return scores
            .Select(kv => new EmojiMatch(_prepared[kv.Key].Entry, kv.Value + UsageBoost(_prepared[kv.Key].Entry, usage, now)))
            .OrderByDescending(m => m.Score)
            .ThenByDescending(m => m.Entry.Popularity)
            .ThenBy(m => m.Entry.Name, StringComparer.Ordinal)
            .Take(limit)
            .ToList();
    }

    // MARK: Explicit search

    /// <summary>
    /// Ranked matches for a typed query (the explicit Ctrl+Shift+E search). <paramref name="skinTone"/> is applied to every
    /// tone-capable result. A query that starts or ends with a tone word (dark wave, light thumbs, brown hand) overrides
    /// it, unless the full query already names an emoji exactly (light bulb) or nothing tone-capable remains (dark moon).
    /// </summary>
    public List<EmojiMatch> Match(
        string query,
        UsageSnapshot? usage = null,
        int limit = 9,
        DateTimeOffset? now = null,
        SkinTone skinTone = SkinTone.None)
    {
        if (limit <= 0) return [];
        usage ??= UsageSnapshot.Empty;
        var at = now ?? DateTimeOffset.UtcNow;
        var words = Words(query);
        if (words.Count == 0) return [];

        var (matches, hasExact) = Rank(words, usage, limit, at);
        if (words.Count >= 2 && !hasExact && SplitSkinTone(words) is (var tone, var rest))
        {
            var (stripped, _) = Rank(rest, usage, int.MaxValue, at);
            var capable = stripped.Where(m => m.Entry.SkinTones.Count == 5).ToList();
            if (capable.Count > 0) return Toned(capable.Take(limit).ToList(), tone);
        }
        return Toned(matches, skinTone);
    }

    private (List<EmojiMatch> Matches, bool HasExactMatch) Rank(List<string> words, UsageSnapshot usage, int limit, DateTimeOffset now)
    {
        var normalized = string.Join(' ', words);
        var scored = new List<(Prepared Candidate, double Base, Tier Tier)>();
        foreach (var candidate in _prepared)
        {
            if (BaseScore(candidate, normalized, words) is (var score, var tier)) scored.Add((candidate, score, tier));
        }

        var hasExact = scored.Any(s => s.Tier == Tier.Exact);
        var hasStrong = hasExact || scored.Any(s => s.Tier == Tier.Prefix);
        var ranked = scored
            .Where(s => !(hasStrong && s.Tier is Tier.Substring or Tier.Fuzzy))
            .Select(s =>
            {
                var score = s.Base + UsageBoost(s.Candidate.Entry, usage, now);
                // Among equal scores an emoji named by the query edges out one that merely lists it as a keyword.
                var namedBonus = s.Tier == Tier.Exact && s.Candidate.Name == normalized ? 10 : 0;
                return (Match: new EmojiMatch(s.Candidate.Entry, score), TieBreak: s.Candidate.Entry.Popularity + namedBonus);
            })
            .OrderByDescending(s => s.Match.Score)
            .ThenByDescending(s => s.TieBreak)
            // Shorter names are the plainer emoji (raised fist before left-facing fist).
            .ThenBy(s => s.Match.Entry.Name.Length)
            .ThenBy(s => s.Match.Entry.Name, StringComparer.Ordinal)
            .Select(s => s.Match);
        return (ranked.Take(limit).ToList(), hasExact);
    }

    // MARK: Skin tones & usage

    private static List<EmojiMatch> Toned(List<EmojiMatch> matches, SkinTone tone) =>
        tone == SkinTone.None ? matches : matches.Select(m => m with { Entry = m.Entry.Applying(tone) }).ToList();

    /// <summary>Picks the usage boost of the emoji or any of its tone variants, so 👍🏾 picks keep boosting 👍.</summary>
    private static double UsageBoost(EmojiEntry entry, UsageSnapshot usage, DateTimeOffset now)
    {
        if (usage.Records.Count == 0) return 0;
        var best = usage.RecencyBoost(entry.Emoji, now);
        foreach (var variant in entry.SkinTones) best = Math.Max(best, usage.RecencyBoost(variant, now));
        return best;
    }

    /// <summary>Splits a leading or trailing tone word off a multi-word query: [dark, wave] → (Dark, [wave]).</summary>
    private static (SkinTone Tone, List<string> Words)? SplitSkinTone(List<string> words)
    {
        static (SkinTone, int)? ToneAt(int start, List<string> words)
        {
            if (start >= words.Count) return null;
            var word = words[start];
            if (word == "medium" && start + 1 < words.Count)
            {
                if (words[start + 1] == "light") return (SkinTone.MediumLight, 2);
                if (words[start + 1] == "dark") return (SkinTone.MediumDark, 2);
            }
            return word switch
            {
                "light" => (SkinTone.Light, 1),
                "medium" => (SkinTone.Medium, 1),
                "dark" => (SkinTone.Dark, 1),
                "brown" => (SkinTone.MediumDark, 1),
                _ => null,
            };
        }
        var filler = new HashSet<string> { "skin", "tone", "toned", "skintone" };

        if (ToneAt(0, words) is (var found, var length))
        {
            var rest = words.Skip(length).Where(w => !filler.Contains(w)).ToList();
            if (rest.Count > 0) return (found, rest);
        }
        foreach (var length2 in new[] { 2, 1 })
        {
            if (words.Count <= length2) continue;
            var start = words.Count - length2;
            if (ToneAt(start, words) is (var tone, var used) && used == length2)
            {
                var rest = words.Take(start).Where(w => !filler.Contains(w)).ToList();
                if (rest.Count > 0) return (tone, rest);
            }
        }
        return null;
    }

    // MARK: Normalisation

    /// <summary>Lowercased, diacritic-free alphanumeric words (Café-au-lait → [cafe, au, lait]).</summary>
    public static List<string> Words(string text)
    {
        var result = new List<string>();
        var current = new StringBuilder();
        foreach (var rune in text.Normalize(NormalizationForm.FormD).EnumerateRunes())
        {
            var category = Rune.GetUnicodeCategory(rune);
            if (category == UnicodeCategory.NonSpacingMark) continue; // diacritics fold away
            if (Rune.IsLetterOrDigit(rune) || category is UnicodeCategory.SpacingCombiningMark
                    or UnicodeCategory.EnclosingMark or UnicodeCategory.LetterNumber or UnicodeCategory.OtherNumber)
            {
                current.Append(Rune.ToLowerInvariant(rune).ToString());
            }
            else if (current.Length > 0)
            {
                result.Add(current.ToString().Normalize(NormalizationForm.FormC));
                current.Clear();
            }
        }
        if (current.Length > 0) result.Add(current.ToString().Normalize(NormalizationForm.FormC));
        return result;
    }

    private sealed class Prepared
    {
        public EmojiEntry Entry { get; }
        public string Name { get; }
        public List<string> Keywords { get; }
        public List<string> Aliases { get; }
        /// <summary>Every distinct word of name + keywords + aliases.</summary>
        public List<string> Vocabulary { get; }
        /// <summary>Every distinct word of name + keywords (no aliases): what an entry is about.</summary>
        public HashSet<string> ContentTokens { get; }
        /// <summary>Name first, then keywords, then aliases.</summary>
        public List<string> Fields { get; }

        public Prepared(EmojiEntry entry)
        {
            Entry = entry;
            static string Normalize(string s) => string.Join(' ', Words(s));
            Name = Normalize(entry.Name);
            Keywords = entry.Keywords.Select(Normalize).Where(s => s.Length > 0).ToList();
            Aliases = entry.Aliases.Select(Normalize).Where(s => s.Length > 0).ToList();
            Fields = [Name, .. Keywords, .. Aliases];

            var seen = new HashSet<string>();
            Vocabulary = [];
            foreach (var field in Fields)
                foreach (var word in field.Split(' ', StringSplitOptions.RemoveEmptyEntries))
                    if (seen.Add(word)) Vocabulary.Add(word);
            ContentTokens = Keywords.Prepend(Name)
                .SelectMany(f => f.Split(' ', StringSplitOptions.RemoveEmptyEntries))
                .ToHashSet();
        }
    }

    // MARK: Scoring

    private static (double Score, Tier Tier)? BaseScore(Prepared candidate, string query, List<string> queryWords)
    {
        // 1. Exact
        if (candidate.Name == query || candidate.Keywords.Contains(query)) return (100, Tier.Exact);
        if (candidate.Aliases.Contains(query)) return (94, Tier.Exact);

        var fields = candidate.Fields;
        double queryLength = query.Length;

        // 2. Prefix of a whole field
        var best = 0.0;
        foreach (var field in fields)
        {
            if (field.StartsWith(query, StringComparison.Ordinal))
                best = Math.Max(best, 75 + 13 * Math.Min(1, queryLength / field.Length));
        }
        if (best > 0) return (best, Tier.Prefix);

        // 3. Word-boundary (62…72) or mid-word substring (62…68) inside a field
        double boundary = 0, substring = 0;
        foreach (var field in fields)
        {
            var at = field.IndexOf(query, StringComparison.Ordinal);
            if (at < 0) continue;
            var ratio = Math.Min(1, queryLength / field.Length);
            if (at == 0 || field[at - 1] == ' ') boundary = Math.Max(boundary, 62 + 10 * ratio);
            else substring = Math.Max(substring, 62 + 6 * ratio);
        }

        // 3b. Multi-word query: every query word sits inside some word of the entry.
        if (queryWords.Count > 1
            && queryWords.All(q => candidate.Vocabulary.Any(v => v.Contains(q, StringComparison.Ordinal))))
        {
            var ratio = Math.Min(1, queryLength / Math.Max(candidate.Name.Length, 1));
            boundary = Math.Max(boundary, 62 + 8 * ratio);
        }

        if (boundary > 0) return (boundary, Tier.Boundary);
        if (substring > 0) return (substring, Tier.Substring);

        // 4. Fuzzy: only for single, reasonably long words, so short or odd input never matches at random.
        if (queryWords.Count != 1 || FuzzyScore(query, candidate.Vocabulary) is not { } fuzzy) return null;
        return (fuzzy, Tier.Fuzzy);
    }

    /// <summary>
    /// Tolerates typos (Levenshtein ≤ 1 for 3–5 letters, ≤ 2 for 6+) and abbreviations
    /// (ordered subsequence covering ≥ 60% of a word that starts with the same letter).
    /// </summary>
    private static double? FuzzyScore(string query, List<string> vocabulary)
    {
        var queryLength = query.Length;
        if (queryLength < 3) return null;
        var maxDistance = queryLength >= 6 ? 2 : 1;
        double? best = null;
        void Consider(double score)
        {
            if (score > (best ?? 0)) best = score;
        }

        foreach (var word in vocabulary)
        {
            if (word.Length < 3) continue;
            // Short queries must at least agree on the first letter; this removes most coincidences.
            if (queryLength == 3 && word[0] != query[0]) continue;

            // Typo against the whole word.
            if (Math.Abs(word.Length - queryLength) <= maxDistance)
            {
                var distance = Levenshtein(query, word);
                if (distance <= maxDistance)
                    Consider(35 + 23 * (1 - (double)distance / Math.Max(queryLength, word.Length)));
            }

            // Typo while typing: the query is close to the start of a longer word.
            if (queryLength >= 4 && word.Length > queryLength)
            {
                var distance = Levenshtein(query, word[..queryLength]);
                if (distance <= 1) Consider(35 + 14 * (1 - (double)distance / queryLength));
            }

            // Abbreviation (pzza → pizza).
            if (word[0] == query[0] && word.Length >= queryLength && IsSubsequence(query, word))
            {
                var coverage = (double)queryLength / word.Length;
                if (coverage >= 0.6) Consider(35 + 20 * coverage);
            }
        }
        return best;
    }

    /// <summary>Classic Levenshtein edit distance using two rolling rows.</summary>
    internal static int Levenshtein(string a, string b)
    {
        if (a.Length == 0) return b.Length;
        if (b.Length == 0) return a.Length;
        var previous = new int[b.Length + 1];
        var current = new int[b.Length + 1];
        for (var j = 0; j <= b.Length; j++) previous[j] = j;
        for (var i = 1; i <= a.Length; i++)
        {
            current[0] = i;
            for (var j = 1; j <= b.Length; j++)
            {
                current[j] = a[i - 1] == b[j - 1]
                    ? previous[j - 1]
                    : Math.Min(Math.Min(previous[j] + 1, current[j - 1] + 1), previous[j - 1] + 1);
            }
            (previous, current) = (current, previous);
        }
        return previous[b.Length];
    }

    private static bool IsSubsequence(string needle, string haystack)
    {
        var index = 0;
        foreach (var c in needle)
        {
            while (index < haystack.Length && haystack[index] != c) index++;
            if (index == haystack.Length) return false;
            index++;
        }
        return true;
    }
}
