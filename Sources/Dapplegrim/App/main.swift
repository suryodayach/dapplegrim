import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    // Before anything reads a setting or looks for adb.
    OldName.bringOver()
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
