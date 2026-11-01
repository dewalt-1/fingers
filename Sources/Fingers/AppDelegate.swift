import AppKit
import Carbon.HIToolbox

/// The app's hub: the window, the menu-bar icon, and the wiring from trackpad to outputs.
///
///   TouchInput ──frame──▶ OSCOutput   (UDP, port 9000)
///                    ├──▶ MIDIOutput  (virtual "Fingers" port)
///                    └──▶ WebServer   (ws://localhost:8765 → the Fingers window and browser pages)
///
/// Frames are produced and sent on TouchInput's queue; only UI updates hop to the main thread.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let touch = TouchInput()
    private let osc = OSCOutput()
    private let midi = MIDIOutput()
    private let web = WebServer()
    private let performance = PerformanceMode()
    private let hotKeys = HotKeys()
    private lazy var window = MainWindow { [weak self] message in self?.handle(message) }
    static let windowShortcut = "⌃⌥⌘F"
    /// The name people see. Code, files, the MIDI port and the bundle ID stay "Fingers".
    static let displayName = "F ● Ingers"

    private var statusItem: NSStatusItem!
    private var trackpads = 0
    private var fingerCount = 0
    private var browserClients = 0
    private var webError: String?

    /// Output switches as seen by the touch queue. Changed from the menu or window via `setOutputs`.
    private struct Outputs { var osc = true, midi = true, web = true }
    private var outputs = Outputs()

    private let defaults = UserDefaults.standard

    func applicationDidFinishLaunching(_ note: Notification) {
        defaults.register(defaults: ["osc": true, "oscBroadcast": false, "midi": true, "web": true])
        NSApp.mainMenu = AppDelegate.mainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        do {
            try web.start()
        } catch {
            webError = "port \(WebServer.port) is busy"
        }
        web.onClientCountChange = { [weak self] n in
            self?.browserClients = n
            self?.pushState()
        }

        osc.broadcast = defaults.bool(forKey: "oscBroadcast")
        setOutputs()

        touch.onFrame = { [weak self] frame in self?.send(frame) }
        if CommandLine.arguments.contains("--demo") {
            touch.startDemo()
        }
        trackpads = touch.start()

        performance.onChange = { [weak self] _ in
            self?.updateIcon()
            self?.pushState()
        }
        hotKeys.register(kVK_ANSI_T) { [weak self] in self?.performance.toggle() }
        hotKeys.register(kVK_ANSI_F) { [weak self] in self?.window.show() }

        // Trackpads stop reporting across sleep; pick them up again on wake.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.reconnect() }

        updateIcon()
        window.show()
    }

    /// Clicking the Dock icon or opening Fingers.app again brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window.show()
        return false
    }

    /// Refreshes the window's controls when coming back from System Settings (e.g. after granting Accessibility).
    func applicationDidBecomeActive(_ note: Notification) {
        pushState()
    }

    /// Closing the window keeps Fingers running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ note: Notification) {
        performance.turnOff()
        touch.stop()
        web.stop()
    }

    // MARK: - Frames (touch queue)

    private func send(_ frame: TouchFrame) {
        if outputs.osc { osc.send(frame) }
        if outputs.midi { midi?.send(frame) }
        web.broadcast(frame, toOtherSites: outputs.web)

        let count = frame.fingers.count
        DispatchQueue.main.async {
            guard self.fingerCount != count else { return }
            self.fingerCount = count
            self.updateIcon()
        }
    }

    /// Copies the saved switches onto the touch queue so frames never read half-changed state.
    private func setOutputs() {
        let next = Outputs(osc: defaults.bool(forKey: "osc"), midi: defaults.bool(forKey: "midi"), web: defaults.bool(forKey: "web"))
        let broadcast = defaults.bool(forKey: "oscBroadcast")
        touch.queue.async {
            self.outputs = next
            self.osc.broadcast = broadcast
        }
    }

    // MARK: - Window

    /// Everything the window's controls need to draw themselves.
    private func pushState() {
        guard window.isVisible else { return }
        window.setState([
            "osc": defaults.bool(forKey: "osc"),
            "oscBroadcast": defaults.bool(forKey: "oscBroadcast"),
            "oscTarget": osc.destinationDescription,
            "midi": defaults.bool(forKey: "midi"),
            "midiAvailable": midi != nil,
            "web": defaults.bool(forKey: "web"),
            "webError": webError ?? "",
            "browserClients": browserClients,
            "performance": performance.isOn,
            "accessibility": AXIsProcessTrusted(),
            "trackpads": trackpads,
            "performanceShortcut": PerformanceMode.shortcut,
            "windowShortcut": AppDelegate.windowShortcut,
        ])
    }

    /// Messages from the window's page.
    private func handle(_ message: [String: Any]) {
        switch message["action"] as? String {
        case "ready":
            pushState()
        case "toggle":
            if let key = message["key"] as? String { flip(key) }
        case "performance":
            performance.toggle()
        case "reconnect":
            reconnect()
        case "copy":
            if let text = message["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        default:
            break
        }
    }

    /// The menus shown at the top of the screen while the window is open.
    private static func mainMenu() -> NSMenu {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "About \(displayName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide \(displayName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit \(displayName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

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

    // MARK: - Menu-bar icon

    private func updateIcon() {
        let symbol = performance.isOn ? "hand.raised.fill" : "hand.point.up.left"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: AppDelegate.displayName)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.title = fingerCount > 0 ? " \(fingerCount)" : ""
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let status: String
        if trackpads == 0 && !CommandLine.arguments.contains("--demo") {
            status = "No trackpad found"
        } else {
            status = "\(fingerCount) finger\(fingerCount == 1 ? "" : "s") down"
        }
        menu.addItem(disabled(status))
        menu.addItem(item("Show \(AppDelegate.displayName)  (\(AppDelegate.windowShortcut))", #selector(showWindow)))
        menu.addItem(.separator())

        menu.addItem(toggle("OSC → \(osc.destinationDescription)", key: "osc"))
        let broadcast = toggle("Send OSC to the local network", key: "oscBroadcast")
        broadcast.indentationLevel = 1
        menu.addItem(broadcast)
        menu.addItem(toggle(midi == nil ? "MIDI (unavailable)" : "MIDI → “Fingers” port", key: "midi"))
        let browserTitle = webError.map { "Browser pages (\($0))" }
            ?? "Browser pages → ws://localhost:\(WebServer.port)" + (browserClients > 0 ? "  ·  \(browserClients) connected" : "")
        menu.addItem(toggle(browserTitle, key: "web"))
        menu.addItem(item("Copy Hydra Snippet", #selector(copyHydraSnippet)))
        menu.addItem(.separator())

        // Without Accessibility, turning it on makes macOS show its own permission prompt.
        let needsPermission = AXIsProcessTrusted() ? "" : "  — needs Accessibility"
        let perf = item("Performance Mode  (\(PerformanceMode.shortcut))\(needsPermission)", #selector(togglePerformance))
        perf.state = performance.isOn ? .on : .off
        menu.addItem(perf)
        menu.addItem(item("Reconnect Trackpads", #selector(reconnect)))
        menu.addItem(.separator())
        menu.addItem(item("Quit \(AppDelegate.displayName)", #selector(NSApplication.terminate(_:)), target: NSApp))
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func item(_ title: String, _ action: Selector, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target ?? self
        return item
    }

    private func toggle(_ title: String, key: String) -> NSMenuItem {
        let item = item(title, #selector(flipFromMenu(_:)))
        item.representedObject = key
        item.state = defaults.bool(forKey: key) ? .on : .off
        return item
    }

    // MARK: - Actions (shared by the menu and the window)

    private func flip(_ key: String) {
        defaults.set(!defaults.bool(forKey: key), forKey: key)
        setOutputs()
        pushState()
    }

    @objc private func flipFromMenu(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String { flip(key) }
    }

    @objc private func showWindow() {
        window.show()
    }

    @objc private func copyHydraSnippet() {
        let snippet = """
        await loadScript('http://localhost:\(WebServer.port)/touch.js')

        osc(() => 5 + touch.x(0) * 60, 0.1, () => touch.y(0) * 2)
          .rotate(() => touch.angle(0))
          .modulate(noise(3), () => touch.pressure(0))
          .out()
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
    }

    @objc private func togglePerformance() {
        performance.toggle()
    }

    @objc private func reconnect() {
        trackpads = touch.restartDevices()
        pushState()
    }
}
