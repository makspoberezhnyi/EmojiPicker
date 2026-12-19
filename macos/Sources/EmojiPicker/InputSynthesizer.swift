import AppKit
import Carbon.HIToolbox

/// Posts synthetic keyboard events. Requires the Accessibility permission to take effect.
enum KeySynth {
    /// Stamped into `eventSourceUserData` of every event we post ("EMJP" "SYNT"), so our own event tap can
    /// tell them apart from real typing and never feeds on its own Shift+← / ⌘V.
    static let syntheticEventTag: Int64 = 0x454D4A50_53594E54

    /// Presses and releases `keyCode` `times` times with `flags` held.
    static func tap(_ keyCode: Int, flags: CGEventFlags = [], times: Int = 1) {
        guard times > 0, let source = CGEventSource(stateID: .hidSystemState) else { return }
        for _ in 0..<times {
            for keyDown in [true, false] {
                guard let event = CGEvent(
                    keyboardEventSource: source,
                    virtualKey: CGKeyCode(keyCode),
                    keyDown: keyDown
                ) else { continue }
                event.flags = flags
                event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                event.post(tap: .cghidEventTap)
            }
        }
    }

    /// The most UTF-16 units one keyboard event reliably carries.
    private static let maxUnicodeEventLength = 20

    /// Types `text` as one synthetic key press carrying the string (no clipboard involved).
    /// Returns `false` when the text is too long for a single event, so the caller can paste instead.
    @discardableResult
    static func type(_ text: String) -> Bool {
        let units = Array(text.utf16)
        guard !units.isEmpty, units.count <= maxUnicodeEventLength,
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return false }

        // Only the key-down carries the text; a string on the key-up makes some apps type it twice.
        down.flags = []
        down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        down.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        up.flags = []
        up.keyboardSetUnicodeString(stringLength: 0, unicodeString: [])
        up.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)

        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// The hot key (⌃⇧E) or the Return/Tab that picked an emoji may still be physically held when we start
    /// synthesizing. Waiting for the modifiers to come up keeps them from leaking into our events.
    static func waitForModifierRelease(timeout: Duration = .milliseconds(450)) async {
        let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline,
              !CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }
}

/// A full copy of the general pasteboard (every item, every type) so it can be put back after
/// we borrow it for a copy/paste round trip.
@MainActor
struct PasteboardSnapshot {
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

    init(_ pasteboard: NSPasteboard = .general) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type: type, data: $0) }
            }
        }
    }

    func restore(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        let restored = items.compactMap { entries -> NSPasteboardItem? in
            guard !entries.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: entry.type) }
            return item
        }
        if !restored.isEmpty { pasteboard.writeObjects(restored) }
    }

    /// Puts `text` on the pasteboard flagged as transient, so clipboard managers skip it.
    /// Returns the pasteboard's change count after writing, to detect interference before restoring.
    @discardableResult
    static func writeTransient(_ text: String, to pasteboard: NSPasteboard = .general) -> Int {
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, transientType], owner: nil)
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: transientType)
        return pasteboard.changeCount
    }
}
