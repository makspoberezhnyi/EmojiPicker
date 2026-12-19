import AppKit

// Top-level code in main.swift runs on the main actor in Swift 6, so the delegate can be created here.
// `delegate` is a global and therefore stays alive for the lifetime of the process
// (NSApplication only keeps a weak reference to its delegate).
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = AppDelegate()
application.delegate = delegate
application.run()
