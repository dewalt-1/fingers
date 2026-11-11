import Foundation
import Testing
@testable import Fingers

@Suite struct OSCEncoding {
    @Test func addressAndTagsArePaddedToFourBytes() {
        // "/multitouch/count" is 17 characters: padded with zeros to 20. ",i" pads to 4.
        let bytes = [UInt8](OSCMessage("/multitouch/count").int(3).encoded())
        #expect(bytes.count == 28)
        #expect(Array(bytes[0..<17]) == Array("/multitouch/count".utf8))
        #expect(Array(bytes[17..<20]) == [0, 0, 0])
        #expect(Array(bytes[20..<24]) == [UInt8(ascii: ","), UInt8(ascii: "i"), 0, 0])
        #expect(Array(bytes[24..<28]) == [0, 0, 0, 3])
    }

    @Test func aStringThatAlreadyFitsStillGetsItsZero() {
        // OSC strings always end in at least one zero, so 4 characters take 8 bytes.
        let bytes = [UInt8](OSCMessage("/abc").encoded())
        #expect(bytes == Array("/abc".utf8) + [0, 0, 0, 0] + [UInt8(ascii: ","), 0, 0, 0])
    }

    @Test func numbersAreBigEndian() {
        let bytes = [UInt8](OSCMessage("/a").float(1).double(1).int(-1).encoded())
        #expect(Array(bytes[4..<8]) == Array(",fdi".utf8))
        #expect(Array(bytes[12..<16]) == [0x3F, 0x80, 0, 0])                 // 1.0 as float32
        #expect(Array(bytes[16..<24]) == [0x3F, 0xF0, 0, 0, 0, 0, 0, 0])     // 1.0 as float64
        #expect(Array(bytes[24..<28]) == [0xFF, 0xFF, 0xFF, 0xFF])           // -1 as int32
    }
}
