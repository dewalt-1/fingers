import Foundation

/// A snapshot of everything the window's switches and the menu-bar menu show. AppDelegate builds
/// a fresh one whenever it's needed. The window's page receives it as JSON, so each property name
/// here is the name the page reads (`s.osc`, `s.trackpads`, … in index.html).
struct AppState: Encodable {
    var osc: Bool
    var oscBroadcast: Bool
    var oscTarget: String            // "127.0.0.1:9000" or "local network:9000"
    var midi: Bool
    var midiAvailable: Bool
    var web: Bool
    var webError: String             // "" while the local server is fine
    var browserClients: Int          // pages from other sites (Hydra, Strudel…) connected right now
    var performance: Bool
    var performanceProblem: String   // "" unless Performance Mode refused to switch on
    var accessibility: Bool          // whether macOS has granted Accessibility
    var trackpads: Int
    var trackpadProblem: String      // "" unless the trackpad's data can't be read
    var performanceShortcut: String
    var windowShortcut: String
}

/// Something the user asked for. The window's page and the menu-bar menu both send these to
/// `AppDelegate.perform`, so a switch does the same thing wherever it's flipped.
enum Command: Equatable {
    case ready                // the window's page has loaded and wants the current state
    case toggle(Setting)      // flip one output switch
    case performance          // switch Performance Mode on or off
    case reconnect            // rescan the trackpads
    case copy(String)         // put this text on the clipboard
    case copyHydraSnippet
    case showWindow

    /// Decodes a message from the window's page, e.g. `{action: "toggle", key: "midi"}`.
    /// Nil when the page sent something this app doesn't know.
    init?(pageMessage body: [String: Any]) {
        switch body["action"] as? String {
        case "ready":
            self = .ready
        case "toggle":
            guard let key = body["key"] as? String, let setting = Setting(rawValue: key) else { return nil }
            self = .toggle(setting)
        case "performance":
            self = .performance
        case "reconnect":
            self = .reconnect
        case "copy":
            guard let text = body["text"] as? String else { return nil }
            self = .copy(text)
        default:
            return nil
        }
    }
}
