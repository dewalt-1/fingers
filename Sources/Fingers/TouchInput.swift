import CMultitouch
import Foundation

/// One finger on the trackpad. `slot` is a small stable index (0 = first finger down),
/// which is what performers map to; `id` is the trackpad's own identifier.
struct Finger {
    var slot: Int
    var id: Int
    var x: Float          // 0…1, left → right
    var y: Float          // 0…1, bottom → top
    var pressure: Float   // 0…1 (normalized, see Calibration)
    var size: Float       // 0…1 (normalized contact size)
    var angle: Float      // radians
    var majorAxis: Float  // raw
    var minorAxis: Float  // raw
    var rawPressure: Float
    var rawSize: Float
    var state: Int        // MultitouchSupport state, 0…7
}

struct TouchFrame {
    var timestamp: Double
    var fingers: [Finger]   // sorted by slot
    var released: [Int]     // slots lifted since the previous frame
}

/// Maps raw trackpad values to 0…1. Measured on a MacBook Force Touch trackpad:
/// pressure reads ~8 resting lightly and ~120–130 pressing hard; size ("total")
/// reads ~0.6 for a light fingertip and saturates around 0.94.
enum Calibration {
    static let maxPressure: Float = 120
    static let minSize: Float = 0.15
    static let maxSize: Float = 0.94

    /// A near-round contact (a normal fingertip) has no orientation, and the trackpad reports
    /// exactly π/2 for it. Only elongated contacts (a flat thumb) report a real angle, 0…π.
    /// Fingers hold their last real angle through round stretches instead of snapping to π/2.
    static func isRoundContact(_ angle: Float) -> Bool { abs(angle - .pi / 2) < 0.0005 }

    static func pressure(_ raw: Float) -> Float { clamp(raw / maxPressure) }
    static func size(_ raw: Float) -> Float { clamp((raw - minSize) / (maxSize - minSize)) }
    private static func clamp(_ v: Float) -> Float { min(max(v, 0), 1) }
}

/// Reads every attached trackpad and turns contacts into slot-stable frames.
final class TouchInput {
    static let maxSlots = 10

    /// Called on `queue` for every frame that has fingers or releases.
    var onFrame: ((TouchFrame) -> Void)?
    let queue = DispatchQueue(label: "fingers.touch")

    private struct Key: Hashable { let device: Int; let id: Int32 }

    private var slotFor: [Key: Int] = [:]
    private var current: [Key: Finger] = [:]
    private var demoTimer: DispatchSourceTimer?

    // The C callback can't capture context, so it reaches the live instance through this.
    fileprivate static weak var active: TouchInput?

    @discardableResult
    func start() -> Int {
        TouchInput.active = self
        return Int(mt_start { contacts, count, timestamp, device in
            guard let input = TouchInput.active, let contacts else { return }
            let copy = Array(UnsafeBufferPointer(start: contacts, count: Int(count)))
            input.queue.async { input.handle(copy, timestamp: timestamp, device: device) }
        })
    }

    func stop() {
        mt_stop()
        demoTimer?.cancel()
        demoTimer = nil
    }

    /// Re-scans trackpads, e.g. after wake or when a Magic Trackpad is connected.
    @discardableResult
    func restartDevices() -> Int {
        mt_stop()
        return start()
    }

    /// Two synthetic fingers circling, for testing outputs without touching the trackpad.
    func startDemo() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let start = Date()
        timer.schedule(deadline: .now(), repeating: 1.0 / 60)
        timer.setEventHandler { [weak self] in
            let t = Float(Date().timeIntervalSince(start))
            func contact(_ id: Int32, _ phase: Float) -> MTContact {
                var c = MTContact()
                c.identifier = id
                c.state = 4
                c.x = 0.5 + 0.35 * cos(t + phase)
                c.y = 0.5 + 0.35 * sin(t * 1.3 + phase)
                c.pressure = Calibration.maxPressure * (0.5 + 0.5 * sin(t * 2 + phase))
                c.size = (Calibration.minSize + Calibration.maxSize) / 2
                c.angle = t.truncatingRemainder(dividingBy: 2 * .pi) - .pi
                return c
            }
            // Second finger lifts and lands every few seconds to exercise slot release.
            var contacts = [contact(1, 0)]
            if Int(t / 3) % 2 == 0 { contacts.append(contact(2, .pi)) }
            self?.handle(contacts, timestamp: Double(t), device: -1)
        }
        timer.resume()
        demoTimer = timer
    }

    private func handle(_ contacts: [MTContact], timestamp: Double, device: Int) {
        var seen = Set<Key>()

        for c in contacts where (3...5).contains(c.state) {
            let key = Key(device: device, id: c.identifier)
            guard let slot = slotFor[key] ?? claimSlot(for: key) else { continue }
            seen.insert(key)
            current[key] = Finger(
                slot: slot,
                id: Int(c.identifier),
                x: c.x,
                y: c.y,
                pressure: Calibration.pressure(c.pressure),
                size: Calibration.size(c.size),
                angle: Calibration.isRoundContact(c.angle) ? (current[key]?.angle ?? c.angle) : c.angle,
                majorAxis: c.majorAxis,
                minorAxis: c.minorAxis,
                rawPressure: c.pressure,
                rawSize: c.size,
                state: Int(c.state)
            )
        }

        // Only this device's fingers can be released by this device's frame.
        var released: [Int] = []
        for key in current.keys where key.device == device && !seen.contains(key) {
            if let slot = slotFor.removeValue(forKey: key) { released.append(slot) }
            current.removeValue(forKey: key)
        }

        if seen.isEmpty && released.isEmpty { return }
        let fingers = current.values.sorted { $0.slot < $1.slot }
        onFrame?(TouchFrame(timestamp: timestamp, fingers: fingers, released: released.sorted()))
    }

    private func claimSlot(for key: Key) -> Int? {
        let used = Set(slotFor.values)
        guard let free = (0..<TouchInput.maxSlots).first(where: { !used.contains($0) }) else { return nil }
        slotFor[key] = free
        return free
    }
}
