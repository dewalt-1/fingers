import AppKit
import WebKit

/// The Fingers window: the same live view as the test page (Web/index.html), shown in an
/// embedded WebKit view instead of a browser tab. The page connects to WebServer like any
/// other page; in here it also gets a message channel to the app for its controls.
///
///   page ── postMessage({action: …}) ──▶ onMessage        (toggle outputs, performance mode, copy)
///   page ◀── fingersApp.setState({…}) ── setState(_:)     (current switches, so the page can draw them)
///
/// While the window is open the app shows a Dock icon and menus; closing it returns to menu-bar only.
final class MainWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private var window: NSWindow?
    private var webView: WKWebView?
    private let onMessage: ([String: Any]) -> Void

    init(onMessage: @escaping ([String: Any]) -> Void) {
        self.onMessage = onMessage
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil { build() }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Sends the app's current state to the page, e.g. {"osc": true, "performance": false, …}.
    func setState(_ state: [String: Any]) {
        guard let webView,
              let data = try? JSONSerialization.data(withJSONObject: state),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.fingersApp && window.fingersApp.setState(\(json))")
    }

    private func build() {
        let config = WKWebViewConfiguration()
        config.userContentController.add(MessageProxy(onMessage), name: "fingers")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.setValue(false, forKey: "drawsBackground")  // no white flash before the page paints
        webView.load(URLRequest(url: URL(string: "http://localhost:\(WebServer.port)/")!))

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
        self.webView = webView
    }

    func windowWillClose(_ notification: Notification) {
        // Tear the page down so it stops receiving frames while nobody's looking.
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "fingers")
        webView = nil
        window = nil
        NSApp.setActivationPolicy(.accessory)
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

/// WebKit keeps a strong reference to its message handler; this proxy stops that
/// reference from keeping the window alive after it closes.
private final class MessageProxy: NSObject, WKScriptMessageHandler {
    private let handle: ([String: Any]) -> Void
    init(_ handle: @escaping ([String: Any]) -> Void) { self.handle = handle }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any] { handle(body) }
    }
}
