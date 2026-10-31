import CoreMIDI
import Foundation

/// A virtual MIDI source called "Fingers" that any DAW or synth can pick as an input.
///
/// Channel 1. For the first five slots (fingers), slot n uses:
///   CC 20+4n  x        CC 21+4n  y        CC 22+4n  pressure        CC 23+4n  size
///   note 60+n on when the finger lands, off when it lifts
/// CC 19 is the number of fingers down.
final class MIDIOutput {
    static let midiSlots = 5

    private var client = MIDIClientRef()
    private var source = MIDIEndpointRef()
    private var lastCC: [UInt8: UInt8] = [:]
    private var down = Set<Int>()

    init?() {
        guard MIDIClientCreateWithBlock("Fingers" as CFString, &client, nil) == noErr,
              MIDISourceCreateWithProtocol(client, "Fingers" as CFString, ._1_0, &source) == noErr
        else { return nil }

        // A fixed unique ID lets DAWs remember MIDI mappings between launches.
        let key = "midiUniqueID"
        var id = Int32(truncatingIfNeeded: UserDefaults.standard.integer(forKey: key))
        if id == 0 {
            id = Int32.random(in: 1...Int32.max)
            UserDefaults.standard.set(Int(id), forKey: key)
        }
        MIDIObjectSetIntegerProperty(source, kMIDIPropertyUniqueID, id)
    }

    deinit {
        MIDIEndpointDispose(source)
        MIDIClientDispose(client)
    }

    func send(_ frame: TouchFrame) {
        var words: [UInt32] = []

        for f in frame.fingers where f.slot < MIDIOutput.midiSlots {
            if down.insert(f.slot).inserted {
                words.append(Self.word(0x90, 60 + UInt8(f.slot), 100))
            }
            let base = 20 + UInt8(f.slot) * 4
            cc(base, f.x, into: &words)
            cc(base + 1, f.y, into: &words)
            cc(base + 2, f.pressure, into: &words)
            cc(base + 3, f.size, into: &words)
        }
        for slot in frame.released where down.remove(slot) != nil {
            words.append(Self.word(0x80, 60 + UInt8(slot), 0))
            cc(20 + UInt8(slot) * 4 + 2, 0, into: &words)
            cc(20 + UInt8(slot) * 4 + 3, 0, into: &words)
        }
        cc(19, raw: UInt8(min(frame.fingers.count, 127)), into: &words)

        guard !words.isEmpty else { return }
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, words.count, words)
        MIDIReceivedEventList(source, &list)
    }

    /// Appends a CC only when its value changed, so idle fingers don't flood the port.
    private func cc(_ number: UInt8, _ value: Float, into words: inout [UInt32]) {
        cc(number, raw: UInt8(min(max(value, 0), 1) * 127), into: &words)
    }

    private func cc(_ number: UInt8, raw value: UInt8, into words: inout [UInt32]) {
        guard lastCC[number] != value else { return }
        lastCC[number] = value
        words.append(Self.word(0xB0, number, value))
    }

    /// Universal MIDI Packet, MIDI 1.0 channel voice message on group 0.
    private static func word(_ status: UInt8, _ data1: UInt8, _ data2: UInt8) -> UInt32 {
        0x2000_0000 | UInt32(status) << 16 | UInt32(data1) << 8 | UInt32(data2)
    }
}
