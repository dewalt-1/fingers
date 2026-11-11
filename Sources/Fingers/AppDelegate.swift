import AppKit
import Carbon.HIToolbox

/// The app's hub: it creates every part and wires them together.
///
/// Touches flow one way, from the trackpad to the outputs:
///
///   TouchInput ──frame──▶ OSCOutput   (UDP, port 9000)
///                    ├──▶ MIDIOutput  (virtual "Fingers" port)
///                    └──▶ WebServer   (ws://localhost:8765 → the Fingers window and browser pages)
///
/// The window and the menu-bar menu are two views of the same thing. Both send a `Command`
/// to `perform`, and both draw themselves from an `AppState`:
///
///   MainWindow ─┐                                  ┌─▶ MainWindow
///               ├── Command ──▶ perform … AppState ─┤
///   StatusMenu ─┘                                  └─▶ StatusMenu
///
/// Frames are produced and sent on TouchInput's queue; only UI updates hop to the main thread.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The name people see. Code, files, the MIDI port and the bundle ID stay "Fingers".
    static let displayName = "F ● Ingers"
    static let windowShortcut = "⌃⌥⌘F"
    /// Posted by a second copy of the app so this one shows its window instead.
    private static let showWindowNotification = Notification.Name("com.bendrusinsky.fingers.showWindow")

    private let touch = TouchInput()
    private let osc = OSCOutput()
    private let midi = MIDIOutput()
    private let web = WebServer()
    private let performance = PerformanceMode()
    private let hotKeys = HotKeys()
    private let settings = Settings()
    private var trackpadWatcher: TrackpadWatcher?
    private lazy var window = MainWindow { [weak self] command in self?.perform(command) }
    private lazy var statusMenu = StatusMenu(
        state: { [unowned self] in self.currentState() },
        perform: { [weak self] command in self?.perform(command) })

    // What the window and menu show. Main thread.
    private var trackpads = 0
    private var fingerCount = 0
    private var browserClients = 0
    private var webError: String?
    private var trackpadProblem: String?

    /// The output switches as the touch queue sees them. Changed only through `setOutputs`.
    private struct Outputs { var osc = true, oscBroadcast = false, midi = true, web = true }
    private var outputs = Outputs()
    /// Touch-queue state: the slots down in the last frame, and how many there were.
    private var heldSlots: [Int] = []
    private var lastCount = 0

    // MARK: - Launch and quit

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

        NSApp.mainMenu = MainMenu.make()

        web.onFailure = { [weak self] reason in self?.webFailed(reason) }
        web.onClientCountChange = { [weak self] count in
            self?.browserClients = count
            self?.pushState()
        }
        do {
            try web.start()
        } catch {
            webFailed("couldn't start: \(error.localizedDescription)")
        }

        setOutputs()

        touch.onFrame = { [weak self] frame in self?.send(frame) }
        touch.onProblem = { [weak self] problem in
            self?.trackpadProblem = problem
            self?.pushState()
        }
        trackpads = touch.start()
        trackpadWatcher = TrackpadWatcher(touch: touch) { [weak self] in self?.reconnect() }

        performance.onChange = { [weak self] _ in
            self?.updateIcon()
            self?.pushState()
        }
        performance.hotKeyRegistered = hotKeys.register(kVK_ANSI_T) { [weak self] in self?.performance.toggle() }
        hotKeys.register(kVK_ANSI_F) { [weak self] in self?.window.show() }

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
            osc: settings.isOn(.osc), oscBroadcast: settings.isOn(.oscBroadcast),
            midi: settings.isOn(.midi), web: settings.isOn(.web))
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

    // MARK: - What the window and menu show

    private func currentState() -> AppState {
        AppState(
            osc: settings.isOn(.osc),
            oscBroadcast: settings.isOn(.oscBroadcast),
            oscTarget: OSCOutput.destinationDescription(broadcast: settings.isOn(.oscBroadcast)),
            midi: settings.isOn(.midi),
            midiAvailable: midi != nil,
            web: settings.isOn(.web),
            webError: webError ?? "",
            browserClients: browserClients,
            performance: performance.isOn,
            performanceProblem: performance.problem ?? "",
            accessibility: AXIsProcessTrusted(),
            trackpads: trackpads,
            trackpadProblem: trackpadProblem ?? "",
            performanceShortcut: PerformanceMode.shortcut,
            windowShortcut: AppDelegate.windowShortcut)
    }

    /// Sends the current state to the window's page. The menu doesn't need this: it asks when it opens.
    private func pushState() {
        guard window.isVisible else { return }
        window.setState(currentState())
    }

    private func updateIcon() {
        statusMenu.update(fingerCount: fingerCount, performance: performance.isOn)
    }

    /// The local server is down, so the window's page and browser tools can't connect.
    /// OSC and MIDI don't depend on it and keep working.
    private func webFailed(_ reason: String) {
        webError = reason
        window.showProblem(reason)
        pushState()
    }

    // MARK: - What the window and menu ask for

    private func perform(_ command: Command) {
        switch command {
        case .ready:
            pushState()
        case .toggle(let setting):
            settings.flip(setting)
            setOutputs()
            pushState()
        case .performance:
            performance.toggle()
        case .reconnect:
            reconnect()
        case .copy(let text):
            copyToClipboard(text)
        case .copyHydraSnippet:
            copyToClipboard(WebServer.hydraSnippet())
        case .showWindow:
            window.show()
        }
    }

    private func reconnect() {
        trackpads = touch.restartDevices()
        pushState()
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
