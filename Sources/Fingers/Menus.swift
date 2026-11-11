import AppKit

/// The menus at the top of the screen while the window is open.
enum MainMenu {
    static func make() -> NSMenu {
        let name = AppDelegate.displayName
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "About \(name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // Needed for ⌘C / ⌘A to work inside the web view.
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        for submenu in [app, edit, windowMenu] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        NSApp.windowsMenu = windowMenu
        return main
    }
}

/// The menu-bar icon and its menu: the same switches as the window, for when the window is closed.
///
/// The menu is rebuilt from a fresh `AppState` every time it opens, so it can't go out of date,
/// and every item sends a `Command` back, exactly as the window's page does.
final class StatusMenu: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let state: () -> AppState
    private let perform: (Command) -> Void
    private var fingerCount = 0

    init(state: @escaping () -> AppState, perform: @escaping (Command) -> Void) {
        self.state = state
        self.perform = perform
        super.init()
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false  // so "Send OSC to the local network" can be greyed out while OSC is off
        statusItem.menu = menu
    }

    /// The icon shows how many fingers are down, and a filled hand while Performance Mode is on.
    func update(fingerCount: Int, performance: Bool) {
        self.fingerCount = fingerCount
        let symbol = performance ? "hand.raised.fill" : "hand.point.up.left"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: AppDelegate.displayName)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.title = fingerCount > 0 ? " \(fingerCount)" : ""
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let s = state()
        menu.removeAllItems()

        let status: String
        if s.trackpads == 0 {
            status = "No trackpad found"
        } else if !s.trackpadProblem.isEmpty {
            status = "Trackpad: \(s.trackpadProblem)"
        } else {
            status = "\(fingerCount) finger\(fingerCount == 1 ? "" : "s") down"
        }
        let statusLine = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(item("Show \(AppDelegate.displayName)  (\(s.windowShortcut))", .showWindow))
        menu.addItem(.separator())

        menu.addItem(item("OSC → \(s.oscTarget)", .toggle(.osc), checked: s.osc))
        let broadcast = item("Send OSC to the local network", .toggle(.oscBroadcast), checked: s.oscBroadcast)
        broadcast.indentationLevel = 1
        broadcast.isEnabled = s.osc
        menu.addItem(broadcast)
        menu.addItem(item(s.midiAvailable ? "MIDI → “Fingers” port" : "MIDI (unavailable)", .toggle(.midi), checked: s.midi))
        let browserTitle = s.webError.isEmpty
            ? "Browser pages → ws://localhost:\(WebServer.port)" + (s.browserClients > 0 ? "  ·  \(s.browserClients) connected" : "")
            : "Browser pages (\(s.webError))"
        menu.addItem(item(browserTitle, .toggle(.web), checked: s.web))
        menu.addItem(item("Copy Hydra Snippet", .copyHydraSnippet))
        menu.addItem(.separator())

        // Without Accessibility, turning it on makes macOS show its own permission prompt.
        let note = !s.performanceProblem.isEmpty ? "  — can't switch on: \(s.performanceProblem)"
            : s.accessibility ? "" : "  — needs Accessibility"
        menu.addItem(item("Performance Mode  (\(s.performanceShortcut))\(note)", .performance, checked: s.performance))
        menu.addItem(item("Reconnect Trackpads", .reconnect))
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit \(AppDelegate.displayName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.target = NSApp
        menu.addItem(quit)
    }

    /// A menu item that sends `command` when chosen.
    private func item(_ title: String, _ command: Command, checked: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(chosen(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = command
        item.state = checked ? .on : .off
        return item
    }

    @objc private func chosen(_ sender: NSMenuItem) {
        if let command = sender.representedObject as? Command { perform(command) }
    }
}
