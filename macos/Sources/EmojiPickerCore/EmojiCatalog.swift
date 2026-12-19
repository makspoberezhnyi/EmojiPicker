import Foundation

public struct EmojiEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String { emoji }
    public let emoji: String
    public let name: String
    public let keywords: [String]
    public let aliases: [String]
    public let popularity: Int
    /// The five single-person skin-tone variants in Fitzpatrick order (light → dark), or `[]` when the emoji has none.
    public let skinTones: [String]

    public init(
        emoji: String,
        name: String,
        keywords: [String],
        aliases: [String] = [],
        popularity: Int = 50,
        skinTones: [String] = []
    ) {
        self.emoji = emoji
        self.name = name
        self.keywords = keywords
        self.aliases = aliases
        self.popularity = popularity
        self.skinTones = skinTones
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        emoji = try container.decode(String.self, forKey: .emoji)
        name = try container.decode(String.self, forKey: .name)
        keywords = try container.decodeIfPresent([String].self, forKey: .keywords) ?? []
        aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        popularity = try container.decodeIfPresent(Int.self, forKey: .popularity) ?? 50
        skinTones = try container.decodeIfPresent([String].self, forKey: .skinTones) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case emoji, name, keywords, aliases, popularity, skinTones
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(emoji, forKey: .emoji)
        try container.encode(name, forKey: .name)
        try container.encode(keywords, forKey: .keywords)
        try container.encode(aliases, forKey: .aliases)
        try container.encode(popularity, forKey: .popularity)
        if !skinTones.isEmpty { try container.encode(skinTones, forKey: .skinTones) }
    }
}

/// A Fitzpatrick skin tone preference. `rawValue` 1…5 indexes `EmojiEntry.skinTones` (light → dark).
public enum SkinTone: Int, CaseIterable, Sendable, Codable {
    case none = 0
    case light = 1
    case mediumLight = 2
    case medium = 3
    case mediumDark = 4
    case dark = 5

    /// Compact swatch for pickers: the default hand for `.none`, otherwise the bare skin-tone modifier.
    public var swatch: String {
        switch self {
        case .none: "👋"
        case .light: "🏻"
        case .mediumLight: "🏼"
        case .medium: "🏽"
        case .mediumDark: "🏾"
        case .dark: "🏿"
        }
    }

    /// A raised hand in this tone (`🖐️` for `.none`), which reads more clearly than a bare colour swatch.
    public var handSample: String {
        self == .none ? "🖐️" : "🖐" + swatch
    }

    public var title: String {
        switch self {
        case .none: "Default"
        case .light: "Light"
        case .mediumLight: "Medium-light"
        case .medium: "Medium"
        case .mediumDark: "Medium-dark"
        case .dark: "Dark"
        }
    }
}

extension EmojiEntry {
    /// The entry in the given tone: `emoji` becomes `skinTones[tone.rawValue - 1]`. Entries without a full set of
    /// five variants (🔥, 🇺🇦, …) and `.none` come back unchanged. `skinTones` is kept so the result can be re-toned.
    public func applying(_ tone: SkinTone) -> EmojiEntry {
        guard tone != .none, skinTones.count == 5 else { return self }
        return EmojiEntry(
            emoji: skinTones[tone.rawValue - 1],
            name: name,
            keywords: keywords,
            aliases: aliases,
            popularity: popularity,
            skinTones: skinTones
        )
    }
}

extension EmojiEntry {
    /// `true` when the entry starts with a code point that has the Unicode `Emoji` property, or is a flag.
    /// Plain pictographs (e.g. 🌢, 🕆) have no emoji glyph and would show up as empty boxes in the picker.
    /// Country flags are pairs of Regional Indicators (U+1F1E6…U+1F1FF), which are *not* `Emoji` themselves
    /// but render as a single flag glyph, so a pair of them counts as renderable.
    public var isRenderableEmoji: Bool {
        let scalars = emoji.unicodeScalars
        guard let first = scalars.first else { return false }
        if first.properties.isEmoji { return true }
        let regionalIndicators: ClosedRange<UInt32> = 0x1F1E6...0x1F1FF
        return regionalIndicators.contains(first.value)
            && scalars.count >= 2
            && scalars.prefix(2).allSatisfy { regionalIndicators.contains($0.value) }
    }
}

public enum EmojiCatalog {
    /// Drops entries that are not real emoji (see `EmojiEntry.isRenderableEmoji`).
    public static func renderable(_ entries: [EmojiEntry]) -> [EmojiEntry] {
        entries.filter(\.isRenderableEmoji)
    }

    /// Name of the SwiftPM-generated resource bundle for this target.
    static let resourceBundleName = "EmojiPicker_EmojiPickerCore.bundle"

    /// `{"schemaVersion": 1, "emojis": [...]}`
    private struct CatalogWrapper: Decodable {
        let emojis: [EmojiEntry]
    }

    /// Decodes either the wrapped `{"schemaVersion": n, "emojis": [...]}` format or a bare array.
    /// Duplicate emoji are dropped (first occurrence wins) so `Identifiable` stays unique.
    public static func decode(from data: Data) throws -> [EmojiEntry] {
        let decoder = JSONDecoder()
        let entries: [EmojiEntry]
        do {
            entries = try decoder.decode(CatalogWrapper.self, from: data).emojis
        } catch let wrapperError {
            guard let bare = try? decoder.decode([EmojiEntry].self, from: data) else {
                throw wrapperError
            }
            entries = bare
        }

        var seen = Set<String>()
        return entries.filter { seen.insert($0.emoji).inserted }
    }

    public static func loadBundled() throws -> [EmojiEntry] {
        guard let url = bundledCatalogURL() else {
            throw CocoaError(
                .fileNoSuchFile,
                userInfo: [NSLocalizedDescriptionKey: "emojis.json was not found in the app bundle or the EmojiPickerCore resource bundle."]
            )
        }
        return try decode(from: Data(contentsOf: url))
    }

    /// Looks for `emojis.json` in every place it can live:
    /// 1. loose in the main bundle (`EmojiPicker.app/Contents/Resources/emojis.json`),
    /// 2. inside the SwiftPM resource bundle shipped in the app's Resources folder,
    /// 3. `Bundle.module` (`swift run`, `swift test`).
    ///
    /// `Bundle.module` is consulted last (and never inside an `.app`) on purpose: SwiftPM's generated
    /// accessor calls `fatalError` when its bundle cannot be located.
    private static func bundledCatalogURL() -> URL? {
        if let url = Bundle.main.url(forResource: "emojis", withExtension: "json") {
            return url
        }

        let candidateRoots = [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap { $0 }
        for root in candidateRoots {
            let bundleURL = root.appendingPathComponent(resourceBundleName)
            if let bundle = Bundle(url: bundleURL),
               let url = bundle.url(forResource: "emojis", withExtension: "json") {
                return url
            }
        }

        // Inside a packaged app the lookups above are exhaustive; asking `Bundle.module` there would crash
        // instead of letting the caller report a missing catalog.
        guard Bundle.main.bundleURL.pathExtension != "app" else { return nil }
        return Bundle.module.url(forResource: "emojis", withExtension: "json")
    }
}
