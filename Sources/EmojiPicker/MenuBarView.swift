import AppKit
import EmojiPickerCore
import SwiftUI

/// Content of the menu bar popover: a standard macOS grouped form, so it looks and scales like System Settings.
struct MenuBarView: View {
    let appState: AppState
    let onRequestAccess: () -> Void
    let onActionChange: (InsertAction) -> Void

    @AppStorage("enterAction") private var enterAction = InsertAction.replace.rawValue
    @AppStorage(SkinTonePreference.defaultsKey) private var preferredSkinTone = SkinTone.none.rawValue
    @AppStorage(LiveSuggestCoordinator.defaultsKey) private var liveSuggestionsEnabled = true
    @State private var draft = ""
    @State private var copiedEmoji: String?
    @FocusState private var draftFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HeaderRow(isTrusted: appState.isTrusted, hotKeyRegistered: appState.hotKeyRegistered)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 4)

            Form {
                if !appState.isTrusted {
                    Section {
                        PermissionRow(action: onRequestAccess)
                    }
                }

                Section {
                    TextField("Try it: type “fire” or “pizza”", text: $draft, axis: .vertical)
                        .lineLimit(1...3)
                        .focused($draftFocused)
                        .labelsHidden()
                }

                Section {
                    Toggle("Suggest while typing", isOn: $liveSuggestionsEnabled)
                    Picker("Return key", selection: $enterAction) {
                        Text("Replaces word").tag(InsertAction.replace.rawValue)
                        Text("Adds after word").tag(InsertAction.append.rawValue)
                    }
                    LabeledContent("Skin tone") {
                        SkinTonePicker(selection: $preferredSkinTone)
                    }
                }

                Section {
                    RecentStrip(recents: appState.recents, copiedEmoji: $copiedEmoji)
                } header: {
                    HStack {
                        Text("Recent")
                        Spacer()
                        if let copiedEmoji {
                            Text("Copied \(copiedEmoji)")
                                .foregroundStyle(.secondary)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.15), value: copiedEmoji)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)

            FooterRow()
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
        }
        .frame(width: 300)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { draftFocused = true }
        .onChange(of: enterAction, initial: true) { _, newValue in
            onActionChange(InsertAction(rawValue: newValue) ?? .replace)
        }
    }
}

// MARK: - Header

private struct HeaderRow: View {
    let isTrusted: Bool
    let hotKeyRegistered: Bool

    private var isReady: Bool { isTrusted && hotKeyRegistered }

    private var statusText: String {
        if !isTrusted { return "Needs Accessibility access" }
        return hotKeyRegistered ? "Ready" : "Shortcut in use by another app"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "face.smiling")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text("EmojiPicker")
                    .font(.headline)
                Label {
                    Text(statusText)
                } icon: {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 6))
                        .foregroundStyle(isReady ? .green : .orange)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Status: \(statusText)")
            }

            Spacer(minLength: 8)

            Text("⌃⇧E")
                .font(.system(.callout, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.quaternary))
                .help("Press ⌃⇧E to search emoji for the word before the cursor")
                .accessibilityLabel("Shortcut: Control Shift E")
        }
    }
}

// MARK: - Permission

private struct PermissionRow: View {
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Accessibility access needed", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.callout.weight(.semibold))
            Text("Needed to suggest emoji in other apps and insert them for you.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Grant Access…", action: action)
                .controlSize(.small)
        }
    }
}

// MARK: - Skin tone

private struct SkinTonePicker: View {
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SkinTone.allCases, id: \.rawValue) { tone in
                let isSelected = selection == tone.rawValue
                Button {
                    selection = tone.rawValue
                } label: {
                    Text(tone.handSample)
                        .font(.system(size: 15))
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.25) : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tone.title)
                .accessibilityLabel("\(tone.title) skin tone")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Skin tone")
    }
}

// MARK: - Recents

private struct RecentStrip: View {
    let recents: [String]
    @Binding var copiedEmoji: String?

    var body: some View {
        if recents.isEmpty {
            Text("Emoji you pick show up here.")
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 2) {
                ForEach(recents.prefix(9), id: \.self) { emoji in
                    Button {
                        copy(emoji)
                    } label: {
                        Text(emoji)
                            .font(.system(size: 18))
                            .frame(width: 27, height: 27)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Copy \(emoji)")
                    .accessibilityLabel("Copy \(emoji)")
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func copy(_ emoji: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(emoji, forType: .string)
        copiedEmoji = emoji
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1300))
            if copiedEmoji == emoji { copiedEmoji = nil }
        }
    }
}

// MARK: - Footer

private struct FooterRow: View {
    private var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
    }

    var body: some View {
        HStack {
            Text("v\(version)")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
                .controlSize(.small)
        }
    }
}
