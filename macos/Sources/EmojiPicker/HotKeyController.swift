import AppKit
import Carbon.HIToolbox

/// Registers the global ⌃⇧E shortcut through Carbon's `RegisterEventHotKey`.
/// This needs no Accessibility permission and fires regardless of which app is frontmost.
@MainActor
final class HotKeyController {
    /// "EMJP"
    private nonisolated static let signature = OSType(0x454D_4A50)
    private nonisolated static let identifier: UInt32 = 1

    /// The Carbon callback is a plain C function pointer and cannot capture context,
    /// so it reaches the live controller through this handle.
    private static weak var active: HotKeyController?

    // Only touched from the main actor and from `deinit`, which cannot be actor-isolated.
    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var handlerRef: EventHandlerRef?

    private let onPress: @MainActor () -> Void

    init(onPress: @escaping @MainActor () -> Void) {
        self.onPress = onPress
    }

    deinit {
        teardown()
    }

    /// Registers the shortcut. Returns `false` when it is already taken by another app.
    @discardableResult
    func start() -> Bool {
        guard hotKeyRef == nil else { return true }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr,
                      hotKeyID.signature == HotKeyController.signature,
                      hotKeyID.id == HotKeyController.identifier else {
                    return OSStatus(eventNotHandledErr)
                }
                Task { @MainActor in
                    HotKeyController.active?.onPress()
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &handlerRef
        )
        guard installStatus == noErr else {
            NSLog("EmojiPicker: could not install hot key handler (\(installStatus))")
            return false
        }

        var ref: EventHotKeyRef?
        let registerStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_E),
            UInt32(controlKey | shiftKey),
            EventHotKeyID(signature: Self.signature, id: Self.identifier),
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard registerStatus == noErr, let ref else {
            NSLog("EmojiPicker: could not register ⌃⇧E (\(registerStatus)) — probably in use by another app")
            teardown()
            return false
        }

        hotKeyRef = ref
        Self.active = self
        return true
    }

    func stop() {
        if Self.active === self { Self.active = nil }
        teardown()
    }

    private nonisolated func teardown() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }
}
