import AppKit
import Carbon.HIToolbox
import EmojiPickerCore
import SwiftUI

/// A hosting view that reacts to the very first click, so tiles work even though the panel is never key.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The floating emoji bar. A borderless, non-activating panel, so the app you are typing in stays active.
///
/// Two presentation modes decide who owns the keyboard:
/// - `.passive`: the automatic as-you-type bar. It is only ordered front: it never becomes key and never
///   takes focus. Keys (`1`–`9`, `Esc`) are intercepted upstream by the event tap, everything else reaches the app.
/// - `.interactive`: the explicit ⌃⇧E bar. With the event tap running, the tap drives it (digits, arrows,
///   Return, Tab, Esc) and the panel only becomes key when the user starts typing a search. Without the tap,
///   the panel activates the app and becomes key so its own key monitor receives the keys.
@MainActor
final class SuggestionPanel: NSPanel {
    enum PresentationMode { case passive, interactive }

    let model: SuggestionBarModel

    /// Called when the user picks an emoji (the panel is still visible).
    var onCommit: ((EmojiEntry, InsertAction) -> Void)?
    /// Called after the panel has been hidden for any reason.
    var onDismiss: (() -> Void)?

    private let hostingView: NSHostingView<SuggestionBarView>
    private var anchor: NSRect = .zero
    private var keyMonitor: Any?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var appSwitchObserver: NSObjectProtocol?
    private var isDismissing = false
    /// Whether the panel may become the key window. `false` keeps the target app's focus untouched.
    private var takesKeyboard = true
    /// The app we pulled the keyboard from; brought back when the panel closes.
    private var appToRestore: NSRunningApplication?

    private(set) var mode: PresentationMode = .interactive
    /// `true` when ⌃⇧E's keys are handled by the global event tap instead of by this panel.
    private(set) var keysViaEventTap = false

    /// Visible and not on its way out.
    var isShowing: Bool { isVisible && !isDismissing }
    /// Invalidates a pending hide when the panel is shown again before its exit animation finished.
    private var presentationGeneration = 0

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }

    init(model: SuggestionBarModel) {
        self.model = model
        self.hostingView = FirstMouseHostingView(rootView: SuggestionBarView(model: model))

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 184, height: SuggestionBarModel.compactPanelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // Order matters: setting `isFloatingPanel` resets `level`, so the level must come last.
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        // We size the panel ourselves; don't let SwiftUI push size constraints onto the window.
        hostingView.sizingOptions = []

        // The native popover material, rounded by a mask image rather than a SwiftUI clip: the corners stay
        // anti-aliased at every scale and the window shadow follows the rounded shape.
        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = Self.roundedMask(radius: SuggestionBarModel.cornerRadius)
        hostingView.frame = background.bounds
        hostingView.autoresizingMask = [.width, .height]
        background.addSubview(hostingView)
        contentView = background

        model.onCommit = { [weak self] entry, action in self?.onCommit?(entry, action) }
        model.onLayoutChange = { [weak self] in self?.resizeToFit() }
    }

    /// A stretchable rounded-rectangle mask (only its corners are fixed), drawn as vectors at any resolution.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    // MARK: Showing

    /// Shows the explicit (⌃⇧E) bar anchored to `anchor` (AppKit screen coordinates).
    /// - Parameter keysViaEventTap: the global event tap is running and will deliver the keys; the panel then
    ///   stays out of the way until the user starts typing a search.
    func present(word: String, anchor: NSRect, defaultAction: InsertAction, copyOnly: Bool, keysViaEventTap: Bool) {
        mode = .interactive
        self.keysViaEventTap = keysViaEventTap
        model.defaultAction = defaultAction
        model.copyOnly = copyOnly
        model.begin(word: word)
        show(anchor: anchor)
    }

    /// Shows the automatic as-you-type bar. It never takes focus and never makes itself key.
    func presentPassive(word: String, matches: [EmojiMatch], anchor: NSRect, defaultAction: InsertAction) {
        mode = .passive
        keysViaEventTap = false
        model.defaultAction = defaultAction
        model.copyOnly = false
        model.beginLive(word: word, matches: matches)
        show(anchor: anchor)
    }

    /// Updates the automatic bar in place while the user keeps typing.
    func updatePassive(word: String, matches: [EmojiMatch]) {
        guard isShowing, mode == .passive else { return }
        model.updateLive(word: word, matches: matches)
    }

    /// Hands the keyboard to the panel (the user started typing a search). Safe to call repeatedly.
    func takeKeyboard() {
        takesKeyboard = true
        if !NSApp.isActive {
            appToRestore = Self.frontmostExternalApp()
            NSApp.activate()
        }
        makeKey()
    }

    private func show(anchor: NSRect) {
        presentationGeneration += 1
        isDismissing = false
        self.anchor = anchor
        appToRestore = nil
        takesKeyboard = mode == .interactive && (model.isEditing || !keysViaEventTap)

        model.setPresented(false)

        alphaValue = 0
        setFrame(targetFrame(width: model.panelWidth, height: model.panelHeight), display: false)
        orderFrontRegardless()
        if takesKeyboard { takeKeyboard() }
        installMonitors()

        fade(to: 1, duration: 0.14)
        model.setPresented(true)
        scheduleShadowRefresh(after: .milliseconds(170))
    }

    private static func frontmostExternalApp() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app
    }

    /// Whether `point` (AppKit screen coordinates) lies on the bar.
    func containsScreenPoint(_ point: CGPoint) -> Bool {
        isShowing && frame.insetBy(dx: -4, dy: -4).contains(point)
    }

    /// Hides the bar with a short fade. Safe to call repeatedly.
    func dismiss() {
        guard isVisible, !isDismissing else { return }
        isDismissing = true
        removeMonitors()
        model.setPresented(false)
        fade(to: 0, duration: 0.08)

        let generation = presentationGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, generation == self.presentationGeneration else { return }
            self.orderOut(nil)
            self.isDismissing = false
            self.takesKeyboard = true
            // If we borrowed the keyboard from another app (search typing, or no event tap), give it back.
            if let app = self.appToRestore, NSApp.isActive { app.activate() }
            self.appToRestore = nil
            self.onDismiss?()
        }
    }

    /// Shows `message` in the hint bar, then closes the panel.
    func flashNotice(_ message: String, closeAfter delay: Duration = .milliseconds(1100)) {
        model.notice = message
        let generation = presentationGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, generation == self.presentationGeneration else { return }
            self.dismiss()
        }
    }

    override func resignKey() {
        super.resignKey()
        // Clicking away (or switching apps) dismisses the bar.
        if isVisible, !isDismissing { dismiss() }
    }

    // MARK: Geometry

    private func resizeToFit() {
        guard isVisible, !isDismissing else { return }
        let frame = targetFrame(width: model.panelWidth, height: model.panelHeight)
        guard frame != self.frame else { return }
        // An animated window resize stretches the content mid-way (blurry); snap instead.
        setFrame(frame, display: true, animate: false)
        scheduleShadowRefresh(after: .milliseconds(30))
    }

    /// Prefers sitting just below the anchor; flips above it near the bottom of the screen.
    private func targetFrame(width: CGFloat, height: CGFloat) -> NSRect {
        let probe = NSPoint(x: anchor.midX, y: anchor.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(probe) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let gap: CGFloat = 6
        var x = anchor.minX - 6
        var y = anchor.minY - gap - height
        if y < visible.minY + 4 {
            y = anchor.maxY + gap
        }
        x = min(max(x, visible.minX + 8), max(visible.minX + 8, visible.maxX - width - 8))
        y = min(max(y, visible.minY + 4), max(visible.minY + 4, visible.maxY - height - 4))
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func fade(to alpha: CGFloat, duration: TimeInterval) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = duration
        NSAnimationContext.current.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animator().alphaValue = alpha
        NSAnimationContext.endGrouping()
    }

    /// The window shadow is derived from the content's shape; refresh it once layout has settled.
    private func scheduleShadowRefresh(after delay: Duration) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            self?.invalidateShadow()
        }
    }

    // MARK: Event monitors

    private func installMonitors() {
        removeMonitors()

        // The passive bar never owns the keyboard; its keys are handled upstream.
        if mode == .interactive {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event) ? nil : event
            }
        }

        // Switching apps (⌘Tab, clicking a Dock icon) leaves the bar pointing at the wrong place.
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self, pid != ProcessInfo.processInfo.processIdentifier else { return }
                self.dismiss()
            }
        }

        // Clicks inside our own app but outside the bar (e.g. the menu bar popover).
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if let self, event.window !== self { self.dismiss() }
            return event
        }

        // Clicks in any other app or on the desktop.
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
    }

    private func removeMonitors() {
        for monitor in [keyMonitor, localClickMonitor, globalClickMonitor] {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
        if let appSwitchObserver { NSWorkspace.shared.notificationCenter.removeObserver(appSwitchObserver) }
        appSwitchObserver = nil
        keyMonitor = nil
        localClickMonitor = nil
        globalClickMonitor = nil
    }

    /// Returns `true` when the event was consumed.
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard isVisible, !isDismissing, event.window === self else { return false }

        // Let an input method finish composing before we treat Return/arrows as commands.
        if (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }

        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let hasCommandModifier = !modifiers.isDisjoint(with: [.command, .control, .option])

        switch Int(event.keyCode) {
        case kVK_Escape:
            dismiss()
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            model.commitSelected(opposite: modifiers.contains(.shift))
            return true
        case kVK_Tab:
            model.commitSelected(opposite: true)
            return true
        case kVK_LeftArrow where !hasCommandModifier:
            model.moveSelection(by: -1)
            return true
        case kVK_RightArrow where !hasCommandModifier:
            model.moveSelection(by: 1)
            return true
        default:
            break
        }

        guard !model.isEditing, !hasCommandModifier,
              let characters = event.charactersIgnoringModifiers, characters.count == 1,
              let character = characters.first else { return false }

        // 1–9 quick-pick.
        if modifiers.isEmpty, character.isASCII, let digit = character.wholeNumberValue, (1...9).contains(digit) {
            model.commit(index: digit - 1)
            return true
        }

        // Any letter starts refining the search.
        if character.isLetter {
            model.beginEditing(appending: event.characters ?? characters)
            return true
        }
        return false
    }
}
