import AppKit
import WebKit

/// The Fingers window: the same live view as the test page (Web/index.html), shown in an
/// embedded WebKit view instead of a browser tab. The page connects to WebServer like any
/// other page; in here it also gets a message channel to the app for its controls.
///
///   page ── postMessage({action: …}) ──▶ onCommand        (decoded into a Command: toggle, performance, copy…)
///   page ◀── fingersApp.setState({…}) ── setState(_:)     (an AppState as JSON, so the page can draw its switches)
///
/// While the window is open the app shows a Dock icon and menus; closing it returns to menu-bar only.
final class MainWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private var window: NSWindow?
    private var webView: WKWebView?
    private let onCommand: (Command) -> Void
    /// Why the page can't be shown (e.g. "port 8765 is busy"); the window shows this instead.
    private var problem: String?
    private var loadAttempts = 0

    init(onCommand: @escaping (Command) -> Void) {
        self.onCommand = onCommand
    }

    /// Replaces the page with a plain explanation when the app's server can't serve it.
    func showProblem(_ reason: String) {
        problem = reason
        loadPage()
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil { build() }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Sends the app's current state to the page, e.g. {"osc": true, "performance": false, …}.
    func setState(_ state: AppState) {
        guard let webView, let data = try? JSONEncoder().encode(state) else { return }
        let json = String(decoding: data, as: UTF8.self)
        webView.evaluateJavaScript("window.fingersApp && window.fingersApp.setState(\(json))")
    }

    private func build() {
        let config = WKWebViewConfiguration()
        config.userContentController.add(MessageProxy(onCommand), name: "fingers")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.setValue(false, forKey: "drawsBackground")  // no white flash before the page paints
        self.webView = webView
        loadAttempts = 0
        loadPage()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = AppDelegate.displayName
        window.minSize = NSSize(width: 520, height: 420)

        // Slightly see-through: a frosted backdrop behind a transparent page.
        // The page reaches up under the title bar, which is drawn transparent over it.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden  // the page shows its own heading
        // Light or dark follows the system; the page's monochrome palette follows the same setting.
        let backdrop = NSVisualEffectView()
        backdrop.material = .popover
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        webView.autoresizingMask = [.width, .height]
        backdrop.addSubview(webView)
        window.contentView = backdrop
        webView.frame = backdrop.bounds
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName("FingersMain")
        if !window.setFrameUsingName("FingersMain") { window.center() }

        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        // Tear the page down so it stops receiving frames while nobody's looking.
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "fingers")
        webView = nil
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: - Loading the page

    private func loadPage() {
        guard let webView else { return }
        if let problem {
            webView.loadHTMLString(MainWindow.problemPage(problem), baseURL: nil)
        } else {
            webView.load(URLRequest(url: URL(string: "http://localhost:\(WebServer.port)/")!))
        }
    }

    /// The server starts a moment after launch, so the first load can lose that race. Try again
    /// for a few seconds before giving up and saying so.
    private func retryLoad(after error: Error) {
        guard problem == nil, (error as NSError).code != NSURLErrorCancelled else { return }
        loadAttempts += 1
        guard loadAttempts <= 10 else {
            showProblem("the window couldn't reach the app's own server")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.loadPage() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        retryLoad(after: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        retryLoad(after: error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadAttempts = 0
    }

    /// WebKit runs the page in a separate process; if that ever dies the view goes blank, so reload.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadPage()
    }

    private static func problemPage(_ reason: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark">
        <body style="margin:0;padding:48px 16px;font:14px/1.5 Arial,sans-serif;background:transparent;color:CanvasText">
        <div style="max-width:560px;margin:0 auto">
        <h1 style="font-size:24px;font-weight:400;margin:0 0 20px">\(AppDelegate.displayName)</h1>
        <p>This view can't be shown: \(reason).</p>
        <p style="opacity:.6">OSC and MIDI are still being sent. Browser pages (Hydra, Strudel, p5) can't connect
        until this is fixed. If another program is using port \(WebServer.port), quit it and open
        \(AppDelegate.displayName) again.</p>
        </div></body>
        """
    }

    // MARK: - Links open in the default browser, not inside the window

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url, url.host != "localhost" {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith config: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { NSWorkspace.shared.open(url) }
        return nil
    }
}

/// Receives the page's messages and turns them into Commands.
///
/// WebKit keeps a strong reference to its message handler; this proxy stops that
/// reference from keeping the window alive after it closes.
private final class MessageProxy: NSObject, WKScriptMessageHandler {
    private let onCommand: (Command) -> Void
    init(_ onCommand: @escaping (Command) -> Void) { self.onCommand = onCommand }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any], let command = Command(pageMessage: body) {
            onCommand(command)
        } else {
            // A mistyped action or setting name in index.html ends up here instead of failing silently.
            NSLog("Fingers: the window's page sent a message the app doesn't know: %@", String(describing: message.body))
        }
    }
}
