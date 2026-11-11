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
    private struct Outputs { var osc = true, oscBroadcast = false, midi = true, web = true }
    private var outputs = Outputs()
    /// Touch-queue state: the slots down in the last frame, and how many there were.
    private var heldSlots: [Int] = []
    private var lastCount = 0

    private var pendingReconnects: [DispatchWorkItem] = []
    private var reconnectsDueUntil = Date.distantPast
    private let defaults = UserDefaults.standard
    /// Posted by a second copy of the app so this one shows its window instead.
    private static let showWindowNotification = Notification.Name("com.bendrusinsky.fingers.showWindow")

    func applicationDidFinishLaunching(_ note: Notification) {
        // Only one copy can own the ports. A second launch asks the first to show its window and quits.
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != .current }) {
            DistributedNotificationCenter.default().postNotificationName(
                AppDelegate.showWindowNotification, object: nil, userInfo: nil, deliverImmediately: true)
            NSApp.terminate(nil)
            return
        }
        DistributedNotificationCenter.default().addObserver(
            forName: AppDelegate.showWindowNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.window.show() }

        defaults.register(defaults: ["osc": true, "oscBroadcast": false, "midi": true, "web": true])
        NSApp.mainMenu = AppDelegate.mainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false  // so "Send OSC to the local network" can be greyed out while OSC is off
        statusItem.menu = menu

        web.onFailure = { [weak self] reason in self?.webFailed(reason) }
        do {
            try web.start()
        } catch {
            webFailed("couldn't start: \(error.localizedDescription)")
        }
        web.onClientCountChange = { [weak self] n in
            self?.browserClients = n
            self?.pushState()
        }

        setOutputs()

        touch.onFrame = { [weak self] frame in self?.send(frame) }
        trackpads = touch.start()

        performance.onChange = { [weak self] _ in
            self?.updateIcon()
            self?.pushState()
        }
        performance.hotKeyRegistered = hotKeys.register(kVK_ANSI_T) { [weak self] in self?.performance.toggle() }
        hotKeys.register(kVK_ANSI_F) { [weak self] in self?.window.show() }

        // Trackpads stop reporting across sleep, and right after waking they aren't ready yet,
        // so an immediate reconnect silently gets nothing. Stop them before sleep, then reconnect
        // a moment after any kind of wake (system, screens on lid open, user switch, unlock).
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.touch.stopDevices()
        }
        let wakes = [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification]
        for name in wakes {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.reconnectAfterWake() }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in self?.reconnectAfterWake() }

        touch.onDevicesChanged = { [weak self] in self?.trackpadsChanged() }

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

        heldSlots = frame.fingers.map(\.slot)
        let count = frame.fingers.count
        guard count != lastCount else { return }
        lastCount = count
        DispatchQueue.main.async {
            self.fingerCount = count
            self.updateIcon()
        }
    }

    /// Copies the saved switches onto the touch queue so frames never read half-changed state.
    private func setOutputs() {
        let next = Outputs(
            osc: defaults.bool(forKey: "osc"), oscBroadcast: defaults.bool(forKey: "oscBroadcast"),
            midi: defaults.bool(forKey: "midi"), web: defaults.bool(forKey: "web"))
        touch.queue.async {
            let previous = self.outputs
            // An output switched off (or OSC re-aimed) while fingers are down would never hear them
            // lift: MIDI notes would hang and receivers would keep them "down". Lift them there first.
            if !self.heldSlots.isEmpty {
                let lift = TouchFrame(timestamp: 0, fingers: [], released: self.heldSlots)
                if previous.osc && (!next.osc || previous.oscBroadcast != next.oscBroadcast) { self.osc.send(lift) }
                if previous.midi && !next.midi { self.midi?.send(lift) }
                if previous.web && !next.web { self.web.broadcast(lift, toOwnPage: false, toOtherSites: true) }
            }
            self.outputs = next
            self.osc.broadcast = next.oscBroadcast
        }
    }

    // MARK: - Window

    /// The local server is down, so the window's page and browser tools can't connect.
    /// OSC and MIDI don't depend on it and keep working.
    private func webFailed(_ reason: String) {
        webError = reason
        window.showProblem(reason)
        pushState()
    }

    /// Everything the window's controls need to draw themselves.
    private func pushState() {
        guard window.isVisible else { return }
        window.setState([
            "osc": defaults.bool(forKey: "osc"),
            "oscBroadcast": defaults.bool(forKey: "oscBroadcast"),
            "oscTarget": OSCOutput.destinationDescription(broadcast: defaults.bool(forKey: "oscBroadcast")),
            "midi": defaults.bool(forKey: "midi"),
            "midiAvailable": midi != nil,
            "web": defaults.bool(forKey: "web"),
            "webError": webError ?? "",
            "browserClients": browserClients,
            "performance": performance.isOn,
            "performanceProblem": performance.problem ?? "",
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
        if trackpads == 0 {
            status = "No trackpad found"
        } else {
            status = "\(fingerCount) finger\(fingerCount == 1 ? "" : "s") down"
        }
        menu.addItem(disabled(status))
        menu.addItem(item("Show \(AppDelegate.displayName)  (\(AppDelegate.windowShortcut))", #selector(showWindow)))
        menu.addItem(.separator())

        menu.addItem(toggle("OSC → \(OSCOutput.destinationDescription(broadcast: defaults.bool(forKey: "oscBroadcast")))", key: "osc"))
        let broadcast = toggle("Send OSC to the local network", key: "oscBroadcast")
        broadcast.indentationLevel = 1
        broadcast.isEnabled = defaults.bool(forKey: "osc")
        menu.addItem(broadcast)
        menu.addItem(toggle(midi == nil ? "MIDI (unavailable)" : "MIDI → “Fingers” port", key: "midi"))
        let browserTitle = webError.map { "Browser pages (\($0))" }
            ?? "Browser pages → ws://localhost:\(WebServer.port)" + (browserClients > 0 ? "  ·  \(browserClients) connected" : "")
        menu.addItem(toggle(browserTitle, key: "web"))
        menu.addItem(item("Copy Hydra Snippet", #selector(copyHydraSnippet)))
        menu.addItem(.separator())

        // Without Accessibility, turning it on makes macOS show its own permission prompt.
        let needsPermission = AXIsProcessTrusted() ? "" : "  — needs Accessibility"
        let problem = performance.problem.map { "  — can't switch on: \($0)" } ?? needsPermission
        let perf = item("Performance Mode  (\(PerformanceMode.shortcut))\(problem)", #selector(togglePerformance))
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

    /// Several wake signals arrive for one wake; collapse them into one reconnect at 1 s,
    /// plus a second at 4 s in case the trackpad still wasn't ready.
    private func reconnectAfterWake() {
        scheduleReconnects(after: [1, 4])
    }

    /// A trackpad was plugged in or removed (e.g. a Magic Trackpad). Rescan shortly, unless a
    /// wake is already about to do it.
    private func trackpadsChanged() {
        guard Date() > reconnectsDueUntil else { return }
        scheduleReconnects(after: [1])
    }

    private func scheduleReconnects(after delays: [Double]) {
        pendingReconnects.forEach { $0.cancel() }
        pendingReconnects = delays.map { delay in
            let work = DispatchWorkItem { [weak self] in self?.reconnect() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
        reconnectsDueUntil = Date().addingTimeInterval(delays.max() ?? 0)
    }
}
