import CryptoKit
import Foundation
import Network

/// A tiny HTTP + WebSocket server on localhost, so browser tools can read touches
/// without certificates or a separate bridge.
///
///   GET /          test page (Web/index.html)
///   GET /touch.js  the browser library (Web/touch.js)
///   WebSocket /    one JSON message per touch frame
///
/// Only listens on the loopback interface, so nothing outside this Mac can connect.
final class WebServer {
    static let port: UInt16 = 8765

    private let queue = DispatchQueue(label: "fingers.web")
    private var listener: NWListener?
    private struct Socket {
        let conn: NWConnection
        /// True for Fingers' own page (the app window or the test page), which always gets frames.
        let ownPage: Bool
    }
    private var sockets: [ObjectIdentifier: Socket] = [:]

    /// Number of connected pages from other sites (Hydra, Strudel…), reported on the main queue.
    var onClientCountChange: ((Int) -> Void)?
    /// Why the server couldn't start, e.g. "port 8765 is busy", reported on the main queue.
    var onFailure: ((String) -> Void)?

    func start() throws {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: WebServer.port)!)
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        // A port already in use doesn't throw above; the listener fails a moment after starting.
        listener.stateUpdateHandler = { [weak self] state in
            guard case .failed(let error) = state else { return }
            let reason: String
            if case .posix(.EADDRINUSE) = error {
                reason = "port \(WebServer.port) is busy"
            } else {
                reason = "couldn't start: \(error.localizedDescription)"
            }
            DispatchQueue.main.async { self?.onFailure?(reason) }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async {
            self.sockets.values.forEach { $0.conn.cancel() }
            self.sockets.removeAll()
            self.reportCount()
        }
    }

    /// Sends a frame to Fingers' own page (unless `toOwnPage` is off), and to other sites' pages
    /// when `toOtherSites` is on.
    func broadcast(_ frame: TouchFrame, toOwnPage: Bool = true, toOtherSites: Bool) {
        let text = WebServer.json(for: frame)
        queue.async {
            let targets = self.sockets.values.filter { $0.ownPage ? toOwnPage : toOtherSites }
            guard !targets.isEmpty else { return }
            let data = WebSocketFrame.text(text)
            for socket in targets {
                socket.conn.send(content: data, completion: .contentProcessed { _ in })
            }
        }
    }

    // MARK: - HTTP

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        readRequest(conn, buffer: Data())
    }

    /// Reads until the end of the HTTP headers, then routes the request.
    private func readRequest(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                self.route(conn, request: HTTPRequest(head))
            } else if done || error != nil || buffer.count > 65_536 {
                conn.cancel()
            } else {
                self.readRequest(conn, buffer: buffer)
            }
        }
    }

    private func route(_ conn: NWConnection, request: HTTPRequest) {
        if request.headers["upgrade"]?.lowercased() == "websocket", let key = request.headers["sec-websocket-key"] {
            let ownOrigins = ["http://localhost:\(WebServer.port)", "http://127.0.0.1:\(WebServer.port)"]
            upgrade(conn, key: key, ownPage: ownOrigins.contains(request.headers["origin"] ?? ""))
            return
        }
        switch (request.method, request.path) {
        case ("OPTIONS", _):
            respond(conn, status: "204 No Content", type: nil, body: Data())
        case ("GET", "/"), ("GET", "/index.html"):
            respond(conn, status: "200 OK", type: "text/html; charset=utf-8", body: WebServer.resource("index.html"))
        case ("GET", "/touch.js"):
            respond(conn, status: "200 OK", type: "text/javascript; charset=utf-8", body: WebServer.resource("touch.js"))
        default:
            respond(conn, status: "404 Not Found", type: "text/plain", body: Data("Not found".utf8))
        }
    }

    private func respond(_ conn: NWConnection, status: String, type: String?, body: Data) {
        var head = "HTTP/1.1 \(status)\r\n"
        if let type { head += "Content-Type: \(type)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        // Let pages on other sites (hydra.ojack.xyz, editor.p5js.org, …) load touch.js.
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Access-Control-Allow-Private-Network: true\r\n"
        head += "Connection: close\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        conn.send(content: data, completion: .contentProcessed { _ in conn.cancel() })
    }

    // MARK: - WebSocket

    private func upgrade(_ conn: NWConnection, key: String, ownPage: Bool) {
        let magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let accept = Data(Insecure.SHA1.hash(data: Data((key + magic).utf8))).base64EncodedString()
        let head = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
        conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })

        let id = ObjectIdentifier(conn)
        sockets[id] = Socket(conn: conn, ownPage: ownPage)
        reportCount()
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.drop(id)
            default: break
            }
        }
        readFrames(conn, buffer: Data())
    }

    /// Browsers only send us pings and close frames; everything else is ignored.
    private func readFrames(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            while let (opcode, payload, used) = WebSocketFrame.parse(buffer) {
                buffer.removeFirst(used)
                switch opcode {
                case 0x8:  // close
                    conn.send(content: WebSocketFrame.make(opcode: 0x8, payload: Data()),
                              completion: .contentProcessed { _ in conn.cancel() })
                    return
                case 0x9:  // ping
                    conn.send(content: WebSocketFrame.make(opcode: 0xA, payload: payload),
                              completion: .contentProcessed { _ in })
                default:
                    break
                }
            }
            if done || error != nil {
                conn.cancel()
            } else {
                self.readFrames(conn, buffer: buffer)
            }
        }
    }

    private func drop(_ id: ObjectIdentifier) {
        if sockets.removeValue(forKey: id) != nil { reportCount() }
    }

    private func reportCount() {
        let count = sockets.values.filter { !$0.ownPage }.count
        DispatchQueue.main.async { self.onClientCountChange?(count) }
    }

    // MARK: - Helpers

    /// Compact JSON: {"t":time,"f":[{"s":slot,"x":…,"y":…,"p":pressure,"z":size,"a":angle,"rp":raw pressure,"rz":raw size}],"r":[released slots]}
    static func json(for frame: TouchFrame) -> String {
        func number(_ value: Float) -> String { String(format: "%.4f", value) }
        let fingers = frame.fingers.map { f in
            "{\"s\":\(f.slot),\"x\":\(number(f.x)),\"y\":\(number(f.y)),\"p\":\(number(f.pressure)),\"z\":\(number(f.size))"
                + ",\"a\":\(number(f.angle)),\"rp\":\(number(f.rawPressure)),\"rz\":\(number(f.rawSize))}"
        }
        let released = frame.released.map(String.init).joined(separator: ",")
        return "{\"t\":\(String(format: "%.4f", frame.timestamp)),\"f\":[\(fingers.joined(separator: ","))],\"r\":[\(released)]}"
    }

    /// Web files live in the app bundle's Resources; during `swift run` they're read from the source tree.
    static func resource(_ name: String) -> Data {
        if let url = Bundle.main.url(forResource: name, withExtension: nil), let data = try? Data(contentsOf: url) {
            return data
        }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Web/\(name)")
        return (try? Data(contentsOf: source)) ?? Data("Missing \(name)".utf8)
    }

    /// The Hydra example shown in the page, for the menu's "Copy Hydra Snippet". It's read out of
    /// index.html (the <code id="hydra-snippet"> element), so there is only one copy to keep right.
    static func hydraSnippet() -> String {
        let page = String(decoding: resource("index.html"), as: UTF8.self)
        guard let start = page.range(of: "<code id=\"hydra-snippet\">"),
              let end = page.range(of: "</code>", range: start.upperBound..<page.endIndex) else {
            return "await loadScript('http://localhost:\(port)/touch.js')"
        }
        return page[start.upperBound..<end.lowerBound]
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

struct HTTPRequest {
    var method = ""
    var path = ""
    var headers: [String: String] = [:]

    init(_ head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        if parts.count >= 2 {
            method = String(parts[0])
            path = String(parts[1].split(separator: "?").first ?? "")
        }
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
    }
}

/// Just enough of RFC 6455: unmasked server frames out, masked client frames in.
enum WebSocketFrame {
    static func text(_ s: String) -> Data { make(opcode: 0x1, payload: Data(s.utf8)) }

    static func make(opcode: UInt8, payload: Data) -> Data {
        var frame = Data([0x80 | opcode])  // 0x80 = "this is the whole message"
        let length = payload.count
        if length < 126 {
            frame.append(UInt8(length))
        } else if length < 65_536 {
            frame.append(126)
            frame.append(contentsOf: [UInt8(length >> 8), UInt8(length & 0xFF)])
        } else {
            frame.append(127)
            frame.append(contentsOf: (0..<8).reversed().map { UInt8((length >> ($0 * 8)) & 0xFF) })
        }
        frame.append(payload)
        return frame
    }

    /// Returns (opcode, unmasked payload, bytes consumed), or nil if the frame isn't complete yet.
    static func parse(_ data: Data) -> (UInt8, Data, Int)? {
        let header = [UInt8](data.prefix(14))
        guard header.count >= 2 else { return nil }
        let opcode = header[0] & 0x0F
        let masked = header[1] & 0x80 != 0
        var length = Int(header[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard header.count >= 4 else { return nil }
            length = Int(header[2]) << 8 | Int(header[3])
            offset = 4
        } else if length == 127 {
            guard header.count >= 10 else { return nil }
            length = (2..<10).reduce(0) { $0 << 8 | Int(header[$1]) }
            offset = 10
        }
        var mask: [UInt8] = []
        if masked {
            guard header.count >= offset + 4 else { return nil }
            mask = Array(header[offset..<offset + 4])
            offset += 4
        }
        // Browsers only ever send this server tiny frames. Anything huge is treated as a
        // request to close, rather than waited for.
        guard length >= 0, length <= 1_000_000 else { return (0x8, Data(), data.count) }
        guard data.count >= offset + length else { return nil }
        let start = data.startIndex + offset
        var payload = [UInt8](data[start..<start + length])
        if masked {
            for i in payload.indices { payload[i] ^= mask[i % 4] }
        }
        return (opcode, Data(payload), offset + length)
    }
}
