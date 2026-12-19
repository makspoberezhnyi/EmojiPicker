using System.Globalization;
using System.Reflection;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace EmojiPicker.Core;

public sealed class EmojiEntry : IEquatable<EmojiEntry>
{
    public string Emoji { get; }
    public string Name { get; }
    public IReadOnlyList<string> Keywords { get; }
    public IReadOnlyList<string> Aliases { get; }
    public int Popularity { get; }
    /// <summary>The five single-person skin-tone variants in Fitzpatrick order (light → dark), or empty.</summary>
    public IReadOnlyList<string> SkinTones { get; }

    public EmojiEntry(
        string emoji,
        string name,
        IReadOnlyList<string>? keywords = null,
        IReadOnlyList<string>? aliases = null,
        int popularity = 50,
        IReadOnlyList<string>? skinTones = null)
    {
        Emoji = emoji;
        Name = name;
        Keywords = keywords ?? [];
        Aliases = aliases ?? [];
        Popularity = popularity;
        SkinTones = skinTones ?? [];
    }

    /// <summary>
    /// The entry in the given tone: <see cref="Emoji"/> becomes <c>SkinTones[tone - 1]</c>. Entries without a full set of
    /// five variants (🔥, 🇺🇦, …) and <see cref="SkinTone.None"/> come back unchanged.
    /// </summary>
    public EmojiEntry Applying(SkinTone tone)
    {
        if (tone == SkinTone.None || SkinTones.Count != 5) return this;
        return new EmojiEntry(SkinTones[(int)tone - 1], Name, Keywords, Aliases, Popularity, SkinTones);
    }

    /// <summary>
    /// <c>true</c> when the entry starts with a code point that has the Unicode <c>Emoji</c> property, or is a flag
    /// (a pair of Regional Indicators, which are not <c>Emoji</c> themselves but render as one glyph).
    /// </summary>
    public bool IsRenderableEmoji
    {
        get
        {
            var runes = Emoji.EnumerateRunes().Take(2).Select(r => r.Value).ToArray();
            if (runes.Length == 0) return false;
            if (EmojiProperty.IsEmoji(runes[0])) return true;
            static bool Regional(int v) => v is >= 0x1F1E6 and <= 0x1F1FF;
            return runes.Length >= 2 && Regional(runes[0]) && Regional(runes[1]);
        }
    }

    public bool Equals(EmojiEntry? other) =>
        other is not null
        && Emoji == other.Emoji
        && Name == other.Name
        && Popularity == other.Popularity
        && Keywords.SequenceEqual(other.Keywords)
        && Aliases.SequenceEqual(other.Aliases)
        && SkinTones.SequenceEqual(other.SkinTones);

    public override bool Equals(object? obj) => Equals(obj as EmojiEntry);
    public override int GetHashCode() => HashCode.Combine(Emoji, Name, Popularity);
    public override string ToString() => $"{Emoji} {Name}";
}

public enum SkinTone
{
    None = 0,
    Light = 1,
    MediumLight = 2,
    Medium = 3,
    MediumDark = 4,
    Dark = 5,
}

public static class SkinToneExtensions
{
    public static IReadOnlyList<SkinTone> All { get; } = Enum.GetValues<SkinTone>();

    /// <summary>Compact swatch for pickers: the default hand for None, otherwise the bare skin-tone modifier.</summary>
    public static string Swatch(this SkinTone tone) => tone switch
    {
        SkinTone.Light => "🏻",
        SkinTone.MediumLight => "🏼",
        SkinTone.Medium => "🏽",
        SkinTone.MediumDark => "🏾",
        SkinTone.Dark => "🏿",
        _ => "👋",
    };

    /// <summary>A raised hand in this tone (🖐️ for None), which reads more clearly than a bare colour swatch.</summary>
    public static string HandSample(this SkinTone tone) => tone == SkinTone.None ? "🖐️" : "🖐" + tone.Swatch();

    public static string Title(this SkinTone tone) => tone switch
    {
        SkinTone.Light => "Light",
        SkinTone.MediumLight => "Medium-light",
        SkinTone.Medium => "Medium",
        SkinTone.MediumDark => "Medium-dark",
        SkinTone.Dark => "Dark",
        _ => "Default",
    };
}

public static class EmojiCatalog
{
    private const string ResourceName = "EmojiPicker.Core.emojis.json";

    /// <summary>Drops entries that are not real emoji (see <see cref="EmojiEntry.IsRenderableEmoji"/>).</summary>
    public static List<EmojiEntry> Renderable(IEnumerable<EmojiEntry> entries) =>
        entries.Where(e => e.IsRenderableEmoji).ToList();

    private sealed class RawEntry
    {
        [JsonPropertyName("emoji")] public string? Emoji { get; set; }
        [JsonPropertyName("name")] public string? Name { get; set; }
        [JsonPropertyName("keywords")] public List<string>? Keywords { get; set; }
        [JsonPropertyName("aliases")] public List<string>? Aliases { get; set; }
        [JsonPropertyName("popularity")] public int? Popularity { get; set; }
        [JsonPropertyName("skinTones")] public List<string>? SkinTones { get; set; }
    }

    private sealed class Wrapper
    {
        [JsonPropertyName("emojis")] public List<RawEntry>? Emojis { get; set; }
    }

    /// <summary>
    /// Decodes either the wrapped <c>{"schemaVersion": n, "emojis": [...]}</c> format or a bare array.
    /// Duplicate emoji are dropped (first occurrence wins).
    /// </summary>
    public static List<EmojiEntry> Decode(string json)
    {
        List<RawEntry> raw;
        using (var doc = JsonDocument.Parse(json))
        {
            raw = doc.RootElement.ValueKind == JsonValueKind.Array
                ? JsonSerializer.Deserialize<List<RawEntry>>(json) ?? []
                : JsonSerializer.Deserialize<Wrapper>(json)?.Emojis
                  ?? throw new JsonException("The catalog has no \"emojis\" array.");
        }

        var seen = new HashSet<string>();
        var entries = new List<EmojiEntry>(raw.Count);
        foreach (var r in raw)
        {
            if (r.Emoji is null || r.Name is null)
                throw new JsonException("Every catalog entry needs \"emoji\" and \"name\".");
            if (!seen.Add(r.Emoji)) continue;
            entries.Add(new EmojiEntry(r.Emoji, r.Name, r.Keywords, r.Aliases, r.Popularity ?? 50, r.SkinTones));
        }
        return entries;
    }

    /// <summary>The catalog compiled into this assembly (shared with the macOS app).</summary>
    public static List<EmojiEntry> LoadBundled()
    {
        using var stream = typeof(EmojiCatalog).Assembly.GetManifestResourceStream(ResourceName)
            ?? throw new FileNotFoundException("emojis.json is not embedded in EmojiPicker.Core.");
        using var reader = new StreamReader(stream, Encoding.UTF8);
        return Decode(reader.ReadToEnd());
    }
}

/// <summary>Small string helpers shared by the port: Swift counts grapheme clusters where C# counts UTF-16 units.</summary>
public static class TextUtil
{
    /// <summary>Number of user-perceived characters (extended grapheme clusters), like Swift's <c>String.count</c>.</summary>
    public static int GraphemeCount(string text) =>
        string.IsNullOrEmpty(text) ? 0 : new StringInfo(text).LengthInTextElements;

    public static bool IsLetter(string textElement) =>
        textElement.Length > 0 && Rune.TryGetRuneAt(textElement, 0, out var r) && Rune.IsLetter(r);

    public static IEnumerable<string> Graphemes(string text)
    {
        var e = StringInfo.GetTextElementEnumerator(text);
        while (e.MoveNext()) yield return (string)e.Current;
    }
}
