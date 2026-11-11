import AppKit

// Starts as a menu-bar app with no Dock icon; MainWindow adds the Dock icon while its window is open.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
