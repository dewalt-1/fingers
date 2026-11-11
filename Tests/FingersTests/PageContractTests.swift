import Foundation
import Testing
@testable import Fingers

// The window's page (Web/index.html) and the app talk in plain names: the page sends
// {action: "toggle", key: "midi"} and reads s.osc, s.trackpads… from the state it's given.
// A typo on either side would fail silently, so these tests read the real page and check
// that every name it uses is one the app knows.

private let page = String(decoding: WebServer.resource("index.html"), as: UTF8.self)

/// Every capture of `pattern`'s first group in `text`.
private func matches(_ pattern: String, in text: String) -> Set<String> {
    let regex = try! NSRegularExpression(pattern: pattern)
    let range = NSRange(text.startIndex..., in: text)
    return Set(regex.matches(in: text, range: range).map { String(text[Range($0.range(at: 1), in: text)!]) })
}

private let exampleState = AppState(
    osc: true, oscBroadcast: false, oscTarget: "127.0.0.1:9000", midi: true, midiAvailable: true,
    web: true, webError: "", browserClients: 0, performance: false, performanceProblem: "",
    accessibility: false, trackpads: 1, trackpadProblem: "", performanceShortcut: "⌃⌥⌘T", windowShortcut: "⌃⌥⌘F")

@Suite struct PageContract {
    @Test func thePageIsFound() {
        #expect(page.contains("<title>"))
    }

    @Test func everySwitchInThePageIsASetting() {
        let keys = matches(#"data-key="(\w+)""#, in: page)
        #expect(keys == Set(Setting.allCases.map(\.rawValue)))
    }

    @Test func everyMessageThePageSendsIsUnderstood() {
        let actions = matches(#"action: '(\w+)'"#, in: page)
        #expect(actions == ["ready", "toggle", "performance", "reconnect", "copy"])
        for action in actions {
            let message: [String: Any] = ["action": action, "key": "osc", "text": "hello"]
            #expect(Command(pageMessage: message) != nil, "the app doesn't know “\(action)”")
        }
    }

    @Test func everyValueThePageReadsIsInTheState() throws {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(exampleState)) as? [String: Any]
        let sent = Set(try #require(json).keys)

        // The part of the page that draws the switches from the state `s`.
        let start = try #require(page.range(of: "setState(s) {"))
        let end = try #require(page.range(of: "app.postMessage({ action: 'ready' })"))
        let read = matches(#"\bs\.(\w+)"#, in: String(page[start.upperBound..<end.lowerBound]))

        #expect(read.isSubset(of: sent), "the page reads \(read.subtracting(sent).sorted()), which the app never sends")
        for setting in Setting.allCases { #expect(sent.contains(setting.rawValue)) }
    }

    @Test func messagesAreDecoded() {
        #expect(Command(pageMessage: ["action": "toggle", "key": "midi"]) == .toggle(.midi))
        #expect(Command(pageMessage: ["action": "copy", "text": "abc"]) == .copy("abc"))
        #expect(Command(pageMessage: ["action": "toggle", "key": "midii"]) == nil)   // a typo
        #expect(Command(pageMessage: ["action": "explode"]) == nil)
        #expect(Command(pageMessage: [:]) == nil)
    }

    @Test func theMenusHydraSnippetComesFromThePage() {
        let snippet = WebServer.hydraSnippet()
        #expect(snippet.hasPrefix("await loadScript('http://localhost:\(WebServer.port)/touch.js')"))
        #expect(snippet.hasSuffix(".out()"))
        #expect(snippet.contains("() => touch.pressure(0)"))
        #expect(!snippet.contains("&gt;") && !snippet.contains("</"))
    }

    @Test func onlyBroadcastingStartsOff() {
        #expect(Setting.allCases.filter { !$0.defaultValue } == [.oscBroadcast])
    }
}
