import AppKit
import ApplicationServices
import EmojiPickerCore
import Observation

/// The user's saved skin tone for tone-capable emoji (👍 → 👍🏾), stored as `SkinTone.rawValue` in `UserDefaults`.
enum SkinTonePreference {
    static let defaultsKey = "preferredSkinTone"

    static var current: SkinTone {
        SkinTone(rawValue: UserDefaults.standard.integer(forKey: defaultsKey)) ?? .none
    }
}

/// Small piece of shared, observable state for the menu bar UI.
@MainActor
@Observable
final class AppState {
    /// Whether the Accessibility permission has been granted.
    var isTrusted: Bool = AXIsProcessTrusted()
    /// `false` when another app already owns ⌃⇧E.
    var hotKeyRegistered: Bool = true
    /// Most recently picked emoji, newest first.
    var recents: [String] = []

    func refreshTrust() {
        let trusted = AXIsProcessTrusted()
        if trusted != isTrusted { isTrusted = trusted }
    }
}
