import Darwin
import Foundation

/// Sends touch frames as OSC over UDP, to this Mac or broadcast to the local network.
///
///   /multitouch/frame         [timestamp(d), count(i)]
///   /multitouch/count         [count(i)]
///   /multitouch/finger/<id>   [x, y, pressure, majorAxis, minorAxis, angle, state(i)]   (old MultitouchOSC layout; pressure is 0…1)
///   /multitouch/slot/<n>      [down(i), x, y, pressure, size]                           (down = 0 once on release, at the last position)
///
/// Used only on TouchInput's queue.
final class OSCOutput {
    static let port: UInt16 = 9000

    var broadcast = false {
        didSet { setBroadcast(broadcast) }
    }

    private let fd: Int32
    /// Where each slot was last seen, so its release can keep the position (it holds, like everywhere else).
    private var lastPosition: [Int: (x: Float, y: Float)] = [:]

    init() {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    }

    deinit { close(fd) }

    /// For the menu and window, which read the saved setting rather than this queue's state.
    static func destinationDescription(broadcast: Bool) -> String {
        "\(broadcast ? "local network" : "127.0.0.1"):\(port)"
    }

    func send(_ frame: TouchFrame) {
        send(OSCMessage("/multitouch/frame").double(frame.timestamp).int(frame.fingers.count))
        send(OSCMessage("/multitouch/count").int(frame.fingers.count))
        for f in frame.fingers {
            send(OSCMessage("/multitouch/finger/\(f.id)")
                .float(f.x).float(f.y).float(f.pressure)
                .float(f.majorAxis).float(f.minorAxis).float(f.angle).int(f.state))
            send(OSCMessage("/multitouch/slot/\(f.slot)")
                .int(1).float(f.x).float(f.y).float(f.pressure).float(f.size))
            lastPosition[f.slot] = (f.x, f.y)
        }
        for slot in frame.released {
            let at = lastPosition.removeValue(forKey: slot) ?? (0.5, 0.5)
            send(OSCMessage("/multitouch/slot/\(slot)").int(0).float(at.x).float(at.y).float(0).float(0))
        }
    }

    private func send(_ message: OSCMessage) {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = OSCOutput.port.bigEndian
        addr.sin_addr.s_addr = broadcast ? INADDR_BROADCAST : inet_addr("127.0.0.1")
        let data = message.encoded()
        data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(fd, bytes.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private func setBroadcast(_ on: Bool) {
        var flag: Int32 = on ? 1 : 0
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &flag, socklen_t(MemoryLayout<Int32>.size))
    }
}

/// Minimal OSC 1.0 message encoder (int32, float32, float64).
struct OSCMessage {
    private let address: String
    private var tags = ","
    private var args = Data()

    init(_ address: String) { self.address = address }

    func int(_ v: Int) -> OSCMessage {
        var m = self
        m.tags += "i"
        withUnsafeBytes(of: Int32(truncatingIfNeeded: v).bigEndian) { m.args.append(contentsOf: $0) }
        return m
    }

    func float(_ v: Float) -> OSCMessage {
        var m = self
        m.tags += "f"
        withUnsafeBytes(of: v.bitPattern.bigEndian) { m.args.append(contentsOf: $0) }
        return m
    }

    func double(_ v: Double) -> OSCMessage {
        var m = self
        m.tags += "d"
        withUnsafeBytes(of: v.bitPattern.bigEndian) { m.args.append(contentsOf: $0) }
        return m
    }

    func encoded() -> Data {
        var data = OSCMessage.padded(address)
        data.append(OSCMessage.padded(tags))
        data.append(args)
        return data
    }

    /// OSC strings are null-terminated and padded to a multiple of 4 bytes.
    private static func padded(_ s: String) -> Data {
        var d = Data(s.utf8)
        d.append(contentsOf: [UInt8](repeating: 0, count: 4 - d.count % 4))
        return d
    }
}
