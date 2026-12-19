import AppKit
import EmojiPickerCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let appState = AppState()
    private let accessibility = AccessibilityController()

    private var usageStore: UsageStore?
    private var matcher: EmojiMatcher?
    private var panel: SuggestionPanel?
    private var hotKey: HotKeyController?
    private var live: LiveSuggestCoordinator?
    private var statusItemController: StatusItemController?
    private var trustPoller: Task<Void, Never>?

    /// Where the emoji will go once one is picked.
    private var activeContext: CaptureContext?
    private var isCapturing = false

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        let entries: [EmojiEntry]
        do {
            entries = EmojiCatalog.renderable(try EmojiCatalog.loadBundled())
        } catch {
            presentFatalError("EmojiPicker could not load its emoji catalog.", detail: error.localizedDescription)
            return
        }

        let usageStore = UsageStore()
        let matcher = EmojiMatcher(entries: entries)
        self.usageStore = usageStore
        self.matcher = matcher
        appState.recents = usageStore.recentEmojis(limit: 8)

        let model = SuggestionBarModel(matcher: matcher, usageStore: usageStore, skinTone: { SkinTonePreference.current })
        let panel = SuggestionPanel(model: model)
        panel.onCommit = { [weak self] entry, action in self?.commit(entry, action: action) }
        panel.onDismiss = { [weak self] in self?.activeContext = nil }
        self.panel = panel

        statusItemController = StatusItemController(
            appState: appState,
            isSuggestionPanelVisible: { [weak panel] in panel?.isVisible ?? false },
            onRequestAccess: { [weak self] in self?.accessibility.requestAccess() },
            onActionChange: { [weak panel] action in panel?.model.defaultAction = action }
        )
        statusItemController?.updateAppearance(isTrusted: appState.isTrusted)

        let hotKey = HotKeyController { [weak self] in self?.handleHotKey() }
        appState.hotKeyRegistered = hotKey.start()
        self.hotKey = hotKey

        // As-you-type suggestions and key routing for the bar. Starts its event tap now if Accessibility
        // access is already granted; the trust poller below starts it as soon as it is granted.
        let live = LiveSuggestCoordinator(
            panel: panel,
            matcher: matcher,
            usageStore: usageStore,
            accessibility: accessibility,
            defaultAction: { Self.storedDefaultAction() },
            skinTone: { SkinTonePreference.current },
            isExplicitCaptureRunning: { [weak self] in self?.isCapturing ?? false },
            setContext: { [weak self] context in self?.activeContext = context }
        )
        self.live = live
        live.start()

        // Accessibility can be granted in System Settings at any time; notice it without a restart.
        trustPoller = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self else { return }
                self.appState.refreshTrust()
                self.statusItemController?.updateAppearance(isTrusted: self.appState.isTrusted)
                self.live?.refreshTap()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        trustPoller?.cancel()
        live?.stop()
        hotKey?.stop()
    }

    // MARK: Hot key

    private func handleHotKey() {
        guard let panel else { return }

        if panel.isShowing {
            // Pressing the shortcut again closes the full picker…
            if panel.mode == .interactive {
                panel.dismiss()
                return
            }
            // …while on the live bar it means "show me more": fall through to the full search.
            panel.dismiss()
        }
        guard !isCapturing else { return }
        live?.willBeginExplicitCapture()
        isCapturing = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isCapturing = false }

            guard let context = await self.accessibility.capture(excluding: panel, matcher: self.matcher) else {
                NSSound.beep() // password field
                return
            }

            self.activeContext = context
            self.appState.refreshTrust()
            panel.present(
                word: context.detectedWord,
                anchor: context.caretScreenRect,
                defaultAction: Self.storedDefaultAction(),
                copyOnly: context.needsAccessibilityToInsert && !self.appState.isTrusted,
                keysViaEventTap: self.live?.isTapActive ?? false
            )
        }
    }

    private static func storedDefaultAction() -> InsertAction {
        InsertAction(rawValue: UserDefaults.standard.string(forKey: "enterAction") ?? "") ?? .replace
    }

    // MARK: Commit

    private func commit(_ entry: EmojiEntry, action: InsertAction) {
        guard let panel else { return }
        guard let context = activeContext else {
            panel.dismiss()
            return
        }

        usageStore?.recordSelection(emoji: entry.emoji)
        appState.recents = usageStore?.recentEmojis(limit: 8) ?? []
        live?.didCommit()

        // Without Accessibility access we cannot type into another app, so hand over the emoji on the clipboard.
        if context.needsAccessibilityToInsert && !accessibility.isTrusted {
            accessibility.copyToClipboard(entry.emoji)
            panel.flashNotice("Copied \(entry.emoji) — press ⌘V to paste")
            return
        }

        activeContext = nil
        panel.dismiss()
        live?.insertionStarted()
        Task { @MainActor [accessibility, live] in
            await accessibility.insert(emoji: entry.emoji, action: action, context: context)
            live?.insertionFinished()
        }
    }

    private func presentFatalError(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: "Quit")
        NSApp.activate()
        alert.runModal()
        NSApp.terminate(nil)
    }
}

// MARK: - Status item & popover

@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let appState: AppState
    private let isSuggestionPanelVisible: () -> Bool
    private var outsideClickMonitor: Any?

    init(
        appState: AppState,
        isSuggestionPanelVisible: @escaping () -> Bool,
        onRequestAccess: @escaping () -> Void,
        onActionChange: @escaping (InsertAction) -> Void
    ) {
        self.appState = appState
        self.isSuggestionPanelVisible = isSuggestionPanelVisible
        super.init()

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: "EmojiPicker")
            image?.isTemplate = true
            button.image = image
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.toolTip = "EmojiPicker — press ⌃⇧E"
        }

        let content = NSHostingController(
            rootView: MenuBarView(
                appState: appState,
                onRequestAccess: onRequestAccess,
                onActionChange: onActionChange
            )
        )
        content.sizingOptions = [.preferredContentSize]

        // `.applicationDefined` keeps the popover open while the suggestion bar (a separate window) takes key
        // focus, so ⌃⇧E works inside "Try it here". Outside clicks are handled by `outsideClickMonitor`.
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = content
    }

    /// Tints the menu bar icon orange while Accessibility access is missing.
    func updateAppearance(isTrusted: Bool) {
        statusItem.button?.contentTintColor = isTrusted ? nil : .systemOrange
        statusItem.button?.toolTip = isTrusted
            ? "EmojiPicker — press ⌃⇧E"
            : "EmojiPicker needs Accessibility access — click to set it up"
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        appState.refreshTrust()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate()
        popover.contentViewController?.view.window?.makeKey()

        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isSuggestionPanelVisible() else { return }
                self.closePopover()
            }
        }
    }

    private func closePopover() {
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }
}
