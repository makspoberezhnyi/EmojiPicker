import AppKit
import EmojiPickerCore
import Observation
import SwiftUI

// MARK: - Model

@MainActor
@Observable
final class SuggestionBarModel {
    static let tileSize = CGSize(width: 34, height: 38)
    static let tileSpacing: CGFloat = 2
    static let inset: CGFloat = 5
    static let searchRowHeight: CGFloat = 26
    static let cornerRadius: CGFloat = 11
    static let compactPanelHeight: CGFloat = tileSize.height + inset * 2
    static let expandedPanelHeight: CGFloat = compactPanelHeight + searchRowHeight + inset
    static let maxResults = 9

    /// Whether the search input row is shown. Hidden whenever we already have a detected word,
    /// and shown only when searching manually (⌃⇧E with no word, or typing letters to refine).
    var showsSearchChip: Bool { isEditing }

    var panelHeight: CGFloat {
        showsSearchChip ? Self.expandedPanelHeight : Self.compactPanelHeight
    }

    static func width(forTileCount count: Int, isPassive: Bool, showsSearchChip: Bool) -> CGFloat {
        let tiles = CGFloat(count) * tileSize.width + CGFloat(max(count - 1, 0)) * tileSpacing + inset * 2
        // Room for the "keep typing" text when there is nothing to show, and for the search field.
        let minimum: CGFloat = showsSearchChip ? 230 : (count == 0 ? 200 : 0)
        return max(minimum, tiles)
    }

    @ObservationIgnored private let matcher: EmojiMatcher
    @ObservationIgnored private let usageStore: UsageStore
    @ObservationIgnored private let entriesByEmoji: [String: EmojiEntry]
    /// The user's preferred skin tone, read fresh on every search so a change in the menu applies immediately.
    @ObservationIgnored private let skinTone: () -> SkinTone

    /// The text being searched for: the word detected before the caret, then whatever the user refines it to.
    private(set) var query = ""
    private(set) var matches: [EmojiMatch] = []
    private(set) var showingRecents = false
    private(set) var selectedIndex = 0
    private(set) var isPresented = false
    /// Bumped whenever the chip should (re)take keyboard focus.
    private(set) var focusRequest = 0

    var hoveredIndex: Int?
    /// `true` while the chip is an editable text field (search mode, or after the user starts typing).
    private(set) var isEditing = false
    var defaultAction: InsertAction = .replace
    /// `true` when we cannot type into the target app (no Accessibility access): Return copies instead.
    var copyOnly = false
    /// Replaces the hint text for a moment (e.g. "Copied").
    var notice: String?
    /// `true` for the automatic as-you-type bar: it never takes the keyboard, so the chip is read-only.
    private(set) var isPassive = false

    @ObservationIgnored var onCommit: ((EmojiEntry, InsertAction) -> Void)?
    @ObservationIgnored var onLayoutChange: (() -> Void)?

    init(matcher: EmojiMatcher, usageStore: UsageStore, skinTone: @escaping () -> SkinTone = { .none }) {
        self.matcher = matcher
        self.usageStore = usageStore
        self.skinTone = skinTone
        // Recents are stored exactly as picked, so a toned pick (👍🏾) must map back to its entry.
        var byEmoji: [String: EmojiEntry] = [:]
        for entry in matcher.entries {
            byEmoji[entry.emoji] = byEmoji[entry.emoji] ?? entry
            for tone in SkinTone.allCases where tone != .none {
                let toned = entry.applying(tone)
                byEmoji[toned.emoji] = byEmoji[toned.emoji] ?? toned
            }
        }
        self.entriesByEmoji = byEmoji
    }

    var panelWidth: CGFloat {
        Self.width(forTileCount: matches.count, isPassive: isPassive, showsSearchChip: showsSearchChip)
    }

    var activeIndex: Int? {
        let index = hoveredIndex ?? selectedIndex
        return matches.indices.contains(index) ? index : nil
    }

    // MARK: Lifecycle

    func begin(word: String) {
        notice = nil
        hoveredIndex = nil
        isPassive = false
        query = word
        isEditing = word.isEmpty
        reload(notifyLayout: false)
        focusRequest += 1
    }

    /// Starts the automatic as-you-type bar with suggestions the caller already computed.
    func beginLive(word: String, matches: [EmojiMatch]) {
        notice = nil
        hoveredIndex = nil
        isPassive = true
        isEditing = false
        showingRecents = false
        query = word
        self.matches = matches
        selectedIndex = 0
        focusRequest += 1
    }

    /// Updates the automatic bar while the user keeps typing.
    func updateLive(word: String, matches: [EmojiMatch]) {
        guard word != query || matches != self.matches else { return }
        query = word
        let sameLayout = matches.count == self.matches.count
        self.matches = matches
        selectedIndex = 0
        hoveredIndex = nil
        if !sameLayout { onLayoutChange?() }
    }

    func setPresented(_ presented: Bool) {
        isPresented = presented
    }

    // MARK: Query

    func setQuery(_ text: String) {
        guard text != query else { return }
        query = text
        reload()
    }

    /// Switches the chip to its editable form, optionally appending the key that started the edit.
    func beginEditing(appending text: String = "") {
        let layoutChanged = !isEditing
        isEditing = true
        notice = nil
        if text.isEmpty {
            focusRequest += 1
            if layoutChanged { onLayoutChange?() }
        } else {
            query += text
            reload()
            focusRequest += 1
        }
    }

    private func reload(notifyLayout: Bool = true) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let recent = usageStore.recentEmojis(limit: Self.maxResults).compactMap { entriesByEmoji[$0] }
            matches = recent.map { EmojiMatch(entry: $0, score: 0) }
            showingRecents = !matches.isEmpty
        } else {
            matches = matcher.match(query: trimmed, usage: usageStore.snapshot(), limit: Self.maxResults, skinTone: skinTone())
            showingRecents = false
        }
        selectedIndex = 0
        hoveredIndex = nil
        if notifyLayout { onLayoutChange?() }
    }

    // MARK: Selection & commit

    func moveSelection(by delta: Int) {
        guard !matches.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + matches.count) % matches.count
        hoveredIndex = nil
    }

    func select(_ index: Int) {
        guard matches.indices.contains(index) else { return }
        selectedIndex = index
    }

    /// Commits the highlighted emoji. `opposite` flips the Return-key default (Shift+Return, Tab).
    func commitSelected(opposite: Bool) {
        guard matches.indices.contains(selectedIndex) else { return }
        let action = copyOnly ? defaultAction : (opposite ? defaultAction.opposite : defaultAction)
        onCommit?(matches[selectedIndex].entry, action)
    }

    /// Quick-pick by position (the 1–9 badges).
    func commit(index: Int, opposite: Bool = false) {
        guard matches.indices.contains(index) else { return }
        selectedIndex = index
        commitSelected(opposite: opposite)
    }
}

// MARK: - Root view

/// One compact row of emoji, like the iPhone keyboard's suggestion strip. The vibrant, rounded background is
/// drawn by the panel itself (`NSVisualEffectView` with a mask image), so its corners and shadow stay crisp.
struct SuggestionBarView: View {
    let model: SuggestionBarModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: SuggestionBarModel.inset) {
            if model.showsSearchChip {
                SearchRow(model: model)
                    .frame(height: SuggestionBarModel.searchRowHeight)
            }
            tileRow
                .frame(height: SuggestionBarModel.tileSize.height)
        }
        .padding(SuggestionBarModel.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(
            RoundedRectangle(cornerRadius: SuggestionBarModel.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
        // The window itself fades; this adds a small settle-in motion unless Reduce Motion is on.
        .offset(y: reduceMotion || model.isPresented ? 0 : -3)
        .animation(
            reduceMotion ? nil : .easeOut(duration: model.isPresented ? 0.14 : 0.08),
            value: model.isPresented
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Emoji suggestions")
    }

    @ViewBuilder
    private var tileRow: some View {
        if let notice = model.notice {
            Label(notice, systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.matches.isEmpty {
            Text(model.query.trimmingCharacters(in: .whitespaces).isEmpty ? "Type to find an emoji" : "No emoji for “\(model.query)”")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: SuggestionBarModel.tileSpacing) {
                ForEach(Array(model.matches.enumerated()), id: \.element.id) { index, match in
                    EmojiTile(
                        emoji: match.entry.emoji,
                        name: match.entry.name,
                        number: index + 1,
                        isSelected: !model.isPassive && index == model.selectedIndex,
                        isHovered: model.hoveredIndex == index
                    )
                    .onHover { hovering in
                        if hovering {
                            model.hoveredIndex = index
                        } else if model.hoveredIndex == index {
                            model.hoveredIndex = nil
                        }
                    }
                    .onTapGesture {
                        // ⇧-click or ⌥-click does the opposite of the Return action (replace ↔ add after).
                        let flags = NSEvent.modifierFlags
                        model.commit(index: index, opposite: flags.contains(.shift) || flags.contains(.option))
                    }
                    .help(Self.title(match.entry.name))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static func title(_ name: String) -> String {
        name.prefix(1).uppercased() + name.dropFirst()
    }
}

// MARK: - Search row (⌃⇧E with no word, or after typing letters into the bar)

struct SearchRow: View {
    let model: SuggestionBarModel

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            ChipTextField(
                text: model.query,
                placeholder: "Search emoji",
                focusRequest: model.focusRequest,
                onChange: { model.setQuery($0) }
            )

            if !model.copyOnly {
                Text(model.defaultAction == .replace ? "↩ Replace  ⇥ Add" : "↩ Add  ⇥ Replace")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search")
    }
}

/// An AppKit text field gives deterministic control over focus and caret placement,
/// which SwiftUI's `TextField` does not (it selects all text when focused programmatically).
private struct ChipTextField: NSViewRepresentable {
    let text: String
    let placeholder: String
    let focusRequest: Int
    let onChange: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12, weight: .medium)
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Search emoji")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.onChange = onChange
        let isComposing = (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if field.stringValue != text, !isComposing {
            field.stringValue = text
        }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            Task { @MainActor in
                guard let window = field.window else { return }
                window.makeFirstResponder(field)
                if let editor = field.currentEditor() {
                    editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
                }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onChange: (String) -> Void = { _ in }
        var lastFocusRequest = -1

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            onChange(field.stringValue)
        }
    }
}

// MARK: - Tile

struct EmojiTile: View {
    let emoji: String
    let name: String
    let number: Int
    let isSelected: Bool
    let isHovered: Bool

    var body: some View {
        VStack(spacing: 0) {
            Text(emoji)
                .font(.system(size: 22))
                .frame(height: 27)
            Text("\(number)")
                .font(.system(size: 9, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.8))
        }
        .frame(width: SuggestionBarModel.tileSize.width, height: SuggestionBarModel.tileSize.height)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(fill)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .animation(.easeOut(duration: 0.08), value: isSelected)
        .animation(.easeOut(duration: 0.08), value: isHovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(number)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var fill: Color {
        if isSelected { return Color.accentColor.opacity(0.22) }
        if isHovered { return Color.primary.opacity(0.08) }
        return .clear
    }
}
