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

extension MTContact {
    /// Whether these numbers could have come from a real finger. The trackpad data is read through
    /// a private, reverse-engineered layout (see CMultitouch.c); if a macOS update changes it, the
    /// values turn to garbage, and garbage shows up here first: a state that isn't 0…7, a position
    /// far off the pad, or a value that isn't a number at all.
    var isPlausible: Bool {
        let onPad: ClosedRange<Float> = -0.5...1.5
        return (0...7).contains(state) && onPad.contains(x) && onPad.contains(y)
            && [pressure, size, angle, majorAxis, minorAxis].allSatisfy { $0.isFinite && abs($0) < 100_000 }
    }
}

/// Reads every attached trackpad and turns contacts into slot-stable frames.
final class TouchInput {
    /// The most fingers tracked at once. touch.js has the same number (`SLOTS`).
    static let maxSlots = 10
    /// How many unreadable frames in a row (about a third of a second) before saying so.
    static let badFramesBeforeProblem = 30
    static let unreadableProblem = "can't read its data (a macOS update may have changed the format)"

    /// Called on `queue` for every frame that has fingers or releases.
    var onFrame: ((TouchFrame) -> Void)?
    /// Called on the main thread when the trackpad's data stops making sense, with words for the
    /// window and menu, and again with nil once it reads properly.
    var onProblem: ((String?) -> Void)?
    /// Called on the main thread when a trackpad is plugged in or removed, so the app can rescan.
    var onDevicesChanged: (() -> Void)? {
        didSet {
            makeActive()
            mt_watch_devices { TouchInput.active?.onDevicesChanged?() }
        }
    }
    let queue = DispatchQueue(label: "fingers.touch")

    private struct Key: Hashable { let device: Int; let id: Int32 }

    // Everything below belongs to `queue`.
    private var slotFor: [Key: Int] = [:]
    private var current: [Key: Finger] = [:]
    private var badFrames = 0

    // The C callbacks can't capture context, so they reach the live instance through this.
    // It's written once, on the main thread, before any trackpad starts; the trackpad's own
    // thread only ever reads it.
    private static weak var active: TouchInput?

    private func makeActive() {
        if TouchInput.active !== self { TouchInput.active = self }
    }

    @discardableResult
    func start() -> Int {
        makeActive()
        return Int(mt_start { contacts, count, timestamp, device in
            guard let input = TouchInput.active, let contacts else { return }
            let copy = Array(UnsafeBufferPointer(start: contacts, count: Int(count)))
            input.queue.async { input.handle(copy, timestamp: timestamp, device: device) }
        })
    }

    func stop() {
        mt_stop()
    }

    /// Re-scans trackpads, e.g. after wake or when a Magic Trackpad is connected.
    @discardableResult
    func restartDevices() -> Int {
        stopDevices()
        return start()
    }

    /// Stops the trackpads (before sleep, or before re-scanning). Any fingers that were down
    /// are released, because their device won't report them lifting.
    func stopDevices() {
        mt_stop()
        queue.async {
            self.releaseAll()
            self.setReadable()
        }
    }

    private func releaseAll() {
        let released = slotFor.values.sorted()
        slotFor.removeAll()
        current.removeAll()
        if !released.isEmpty { onFrame?(TouchFrame(timestamp: 0, fingers: [], released: released)) }
    }

    /// Garbage is never passed on. After enough of it in a row, the fingers that were down are
    /// lifted (nothing readable will report them lifting) and the app is told.
    private func dropUnreadableFrame() {
        badFrames += 1
        guard badFrames == TouchInput.badFramesBeforeProblem else { return }
        releaseAll()
        DispatchQueue.main.async { self.onProblem?(TouchInput.unreadableProblem) }
    }

    private func setReadable() {
        let hadProblem = badFrames >= TouchInput.badFramesBeforeProblem
        badFrames = 0
        if hadProblem { DispatchQueue.main.async { self.onProblem?(nil) } }
    }

    /// Turns one trackpad's contacts into a frame: gives new fingers a slot, updates the ones
    /// still down, and reports the ones that lifted. Runs on `queue`.
    func handle(_ contacts: [MTContact], timestamp: Double, device: Int) {
        guard contacts.allSatisfy(\.isPlausible) else {
            dropUnreadableFrame()
            return
        }
        if badFrames > 0 { setReadable() }

        var seen = Set<Key>()

        // "Down" means states 3…5 (touching); the others are a finger hovering, arriving or leaving.
        for contact in contacts where (3...5).contains(contact.state) {
            let key = Key(device: device, id: contact.identifier)
            guard let slot = slotFor[key] ?? claimSlot(for: key) else { continue }
            seen.insert(key)
            let heldAngle = current[key]?.angle ?? contact.angle
            current[key] = Finger(
                slot: slot,
                id: Int(contact.identifier),
                x: contact.x,
                y: contact.y,
                pressure: Calibration.pressure(contact.pressure),
                size: Calibration.size(contact.size),
                angle: Calibration.isRoundContact(contact.angle) ? heldAngle : contact.angle,
                majorAxis: contact.majorAxis,
                minorAxis: contact.minorAxis,
                rawPressure: contact.pressure,
                rawSize: contact.size,
                state: Int(contact.state)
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
