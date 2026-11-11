import Foundation
import Testing
@testable import Fingers

private let finger = Finger(slot: 2, id: 9, x: 0.25, y: 0.5, pressure: 1, size: 0.125, angle: 1.5,
                            majorAxis: 10, minorAxis: 8, rawPressure: 120, rawSize: 0.25, state: 4)

@Suite struct WebMessages {
    @Test func aFrameBecomesCompactJSON() throws {
        let frame = TouchFrame(timestamp: 12.5, fingers: [finger], released: [0, 3])
        let text = WebServer.json(for: frame)
        #expect(text == #"{"t":12.5000,"f":[{"s":2,"x":0.2500,"y":0.5000,"p":1.0000,"z":0.1250,"a":1.5000,"rp":120.0000,"rz":0.2500}],"r":[0,3]}"#)
        // And it really is JSON a browser can parse.
        let parsed = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        #expect((parsed?["r"] as? [Int]) == [0, 3])
    }

    @Test func aLiftFrameHasNoFingers() {
        let text = WebServer.json(for: TouchFrame(timestamp: 0, fingers: [], released: [1]))
        #expect(text == #"{"t":0.0000,"f":[],"r":[1]}"#)
    }

    @Test func requestsAreParsed() {
        let request = HTTPRequest("GET /touch.js?v=2 HTTP/1.1\r\nHost: localhost:8765\r\nSec-WebSocket-Key:  abc ")
        #expect(request.method == "GET")
        #expect(request.path == "/touch.js")
        #expect(request.headers["host"] == "localhost:8765")
        #expect(request.headers["sec-websocket-key"] == "abc")
    }
}

@Suite struct WebSocketFrames {
    @Test func shortTextFrame() {
        #expect([UInt8](WebSocketFrame.text("hi")) == [0x81, 2, UInt8(ascii: "h"), UInt8(ascii: "i")])
    }

    @Test func longerFramesUseATwoByteLength() {
        let frame = [UInt8](WebSocketFrame.text(String(repeating: "x", count: 300)))
        #expect(Array(frame[0..<4]) == [0x81, 126, 0x01, 0x2C])   // 300 = 0x012C
        #expect(frame.count == 304)
    }

    @Test func aMaskedFrameFromABrowserIsUnmasked() throws {
        // Browsers scramble what they send with a 4-byte mask.
        let mask: [UInt8] = [1, 2, 3, 4]
        let payload = Array("ping".utf8)
        let masked = payload.enumerated().map { $0.element ^ mask[$0.offset % 4] }
        let header: [UInt8] = [0x89, 0x80 | 4]   // 0x89 = a whole ping; 0x80 | 4 = masked, 4 bytes long
        let next: [UInt8] = [0xFF]               // one extra byte, which belongs to the next frame
        let data = Data(header + mask + masked + next)

        let (opcode, body, used) = try #require(WebSocketFrame.parse(data))
        #expect(opcode == 0x9)
        #expect([UInt8](body) == payload)
        #expect(used == data.count - 1)
    }

    @Test func anIncompleteFrameWaits() {
        #expect(WebSocketFrame.parse(Data([0x81])) == nil)
        #expect(WebSocketFrame.parse(Data([0x81, 5, 1, 2])) == nil)
    }

    @Test func parsingWorksPartWayIntoABuffer() throws {
        // After the first frame is removed, the buffer no longer starts at index 0.
        var buffer = Data([0x81, 1, 65, 0x81, 1, 66])
        buffer.removeFirst(3)
        let (_, body, used) = try #require(WebSocketFrame.parse(buffer))
        #expect([UInt8](body) == [66])
        #expect(used == 3)
    }

    @Test func anAbsurdLengthClosesTheConnection() throws {
        let data = Data([0x81, 127, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        let (opcode, _, _) = try #require(WebSocketFrame.parse(data))
        #expect(opcode == 0x8)
    }
}
