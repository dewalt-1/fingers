import CMultitouch
import Foundation
import Testing
@testable import Fingers

// These tests hand TouchInput made-up contacts directly and look at the frames it produces.
// Nothing here starts a trackpad, opens a window or sends anything.

/// A contact as the trackpad would report it. State 4 is "touching".
private func contact(_ id: Int32, x: Float = 0.5, y: Float = 0.5, state: Int32 = 4,
                     pressure: Float = 60, angle: Float = .pi / 2) -> MTContact {
    MTContact(identifier: id, state: state, x: x, y: y, size: 0.6, pressure: pressure,
              angle: angle, majorAxis: 10, minorAxis: 8)
}

/// A TouchInput plus a list of every frame it has sent.
private final class Pad {
    let input = TouchInput()
    var frames: [TouchFrame] = []

    init() { input.onFrame = { [unowned self] frame in self.frames.append(frame) } }

    /// Feeds one sensor frame and returns the frame that came out, if any.
    @discardableResult
    func report(_ contacts: [MTContact], device: Int = 1) -> TouchFrame? {
        let before = frames.count
        input.handle(contacts, timestamp: 1, device: device)
        return frames.count > before ? frames.last : nil
    }
}

@Suite struct Slots {
    @Test func fingersGetTheLowestFreeSlot() {
        let pad = Pad()
        // Trackpad IDs are arbitrary; slots count up from 0 in the order fingers land.
        #expect(pad.report([contact(7)])?.fingers.map(\.slot) == [0])
        #expect(pad.report([contact(7), contact(3)])?.fingers.map(\.id) == [7, 3])

        // The first finger lifts: its slot is reported released, and the other keeps slot 1.
        let afterLift = pad.report([contact(3)])
        #expect(afterLift?.released == [0])
        #expect(afterLift?.fingers.map(\.slot) == [1])

        // A new finger takes the freed slot 0.
        let afterNew = pad.report([contact(3), contact(9)])
        #expect(afterNew?.fingers.map(\.id) == [9, 3])
        #expect(afterNew?.fingers.map(\.slot) == [0, 1])
    }

    @Test func aLiftIsReportedOnce() {
        let pad = Pad()
        pad.report([contact(1)])
        #expect(pad.report([])?.released == [0])
        #expect(pad.report([]) == nil)  // an empty pad sends nothing
    }

    @Test func hoveringFingersDontCount() {
        let pad = Pad()
        #expect(pad.report([contact(1, state: 2)]) == nil)
        // A finger on its way up (state 6 or 7) counts as lifted.
        pad.report([contact(1)])
        #expect(pad.report([contact(1, state: 7)])?.released == [0])
    }

    @Test func twoTrackpadsDontShareSlots() {
        let pad = Pad()
        pad.report([contact(5)], device: 1)
        let both = pad.report([contact(5)], device: 2)   // same ID, other trackpad
        #expect(both?.fingers.map(\.slot) == [0, 1])

        // An empty frame from trackpad 2 lifts only its own finger.
        let afterLift = pad.report([], device: 2)
        #expect(afterLift?.released == [1])
        #expect(afterLift?.fingers.map(\.slot) == [0])
    }

    @Test func atMostTenFingers() {
        let pad = Pad()
        let frame = pad.report((1...12).map { contact(Int32($0)) })
        #expect(frame?.fingers.map(\.slot) == Array(0..<TouchInput.maxSlots))
    }

    @Test func aRoundFingertipKeepsItsLastRealAngle() {
        let pad = Pad()
        #expect(pad.report([contact(1, angle: 1.0)])?.fingers.first?.angle == 1.0)
        // π/2 is what the trackpad says when it can't tell; the finger holds 1.0.
        #expect(pad.report([contact(1, angle: .pi / 2)])?.fingers.first?.angle == 1.0)
        #expect(pad.report([contact(1, angle: 2.0)])?.fingers.first?.angle == 2.0)
    }

    @Test func valuesAreScaledToZeroToOne() {
        let pad = Pad()
        let finger = pad.report([contact(1, x: 0.25, y: 0.75, pressure: 60)])?.fingers.first
        #expect(finger?.x == 0.25)
        #expect(finger?.y == 0.75)
        #expect(finger?.pressure == 0.5)        // 60 of Calibration.maxPressure (120)
        #expect(finger?.rawPressure == 60)
        #expect(Calibration.pressure(500) == 1)
        #expect(Calibration.size(0.05) == 0)
        #expect(Calibration.size(2) == 1)
    }
}

@Suite struct UnreadableData {
    /// What a contact looks like when the private layout has shifted: a float read as the state.
    private let garbage = contact(1, state: 1_065_353_216)

    @Test func plausibility() {
        #expect(contact(1).isPlausible)
        #expect(contact(1, state: 7).isPlausible)
        #expect(!garbage.isPlausible)
        #expect(!contact(1, x: 40).isPlausible)
        #expect(!contact(1, pressure: .nan).isPlausible)
        #expect(!contact(1, angle: .infinity).isPlausible)
    }

    @Test func garbageIsNeverPassedOn() {
        let pad = Pad()
        pad.report([contact(1)])
        // One unreadable contact spoils the whole frame.
        #expect(pad.report([contact(1), garbage]) == nil)
        // A readable frame afterwards carries on as if nothing happened.
        #expect(pad.report([contact(1)])?.fingers.map(\.slot) == [0])
    }

    @Test func enoughGarbageLiftsFingersAndReportsAProblem() async {
        let pad = Pad()
        var problems: [String?] = []
        pad.input.onProblem = { problems.append($0) }
        pad.report([contact(1)])

        for _ in 1..<TouchInput.badFramesBeforeProblem { pad.report([garbage]) }
        #expect(pad.frames.count == 1)                   // nothing yet
        #expect(pad.report([garbage])?.released == [0])  // the held finger is lifted

        // The problem is reported on the main thread; wait for it to get there.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(problems == [TouchInput.unreadableProblem])

        // Readable data again clears it.
        pad.report([contact(1)])
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(problems == [TouchInput.unreadableProblem, nil])
    }
}
