import XCTest
@testable import DapplegrimCore

/// The bytes that go between the Mac and scrcpy's server on the phone. The expected ones are from scrcpy's own tests and source.
final class MirrorTests: XCTestCase {
    /// Hands out a stream a piece at a time, as a socket would.
    private func reader(_ bytes: [UInt8]) -> MirrorWire.Read {
        var left = bytes[...]
        return { n in
            guard left.count >= n else { throw MirrorError.ended }
            defer { left = left.dropFirst(n) }
            return Array(left.prefix(n))
        }
    }

    func testWhatThePhoneSends() throws {
        var stream: [UInt8] = Array("motorola edge".utf8) + [UInt8](repeating: 0, count: 64 - 13) + Array("h264".utf8)
        stream += [0x80, 0, 0, 0, 0, 0, 0x03, 0x60, 0, 0, 0x07, 0x80]                       // a session: 864 by 1920
        stream += [0x40, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 7, 8, 9]                          // config, 3 bytes
        stream += [0x20, 0, 0, 0, 0, 0x0F, 0x42, 0x40, 0, 0, 0, 2, 1, 2]                    // a key frame at one second
        stream += [0x00, 0, 0, 0, 0, 0x1E, 0x84, 0x80, 0, 0, 0, 1, 5]                       // a frame at two
        stream += [0x80, 0, 0, 1, 0, 0, 0x07, 0x80, 0, 0, 0x03, 0x60]                       // turned on its side
        let read = reader(stream)
        XCTAssertEqual(try MirrorWire.name(read), "motorola edge")
        XCTAssertNoThrow(try MirrorWire.codec(read))
        XCTAssertEqual(try MirrorWire.packet(read), .session(width: 864, height: 1920))
        XCTAssertEqual(try MirrorWire.packet(read), .config(Data([7, 8, 9])))
        XCTAssertEqual(try MirrorWire.packet(read), .frame(Data([1, 2]), pts: 1_000_000, isKey: true))
        XCTAssertEqual(try MirrorWire.packet(read), .frame(Data([5]), pts: 2_000_000, isKey: false))
        XCTAssertEqual(try MirrorWire.packet(read), .session(width: 1920, height: 864))
        XCTAssertThrowsError(try MirrorWire.packet(read)) { XCTAssertEqual($0 as? MirrorError, .ended) }

        // Another kind of video can't be shown, and a size that can't be right means the two sides have lost step.
        XCTAssertThrowsError(try MirrorWire.codec(reader(Array("h265".utf8))))
        XCTAssertThrowsError(try MirrorWire.packet(reader([0, 0, 0, 0, 0, 0, 0, 0, 0x7F, 0xFF, 0xFF, 0xFF])))
    }

    func testClipboardComingBack() throws {
        let read = reader([1, 0, 0, 0, 0, 0, 0, 0, 9] + [2, 0, 1, 0, 2, 0xAA, 0xBB] + [0, 0, 0, 0, 5] + Array("héllo".utf8.prefix(5)) + [9])
        XCTAssertNil(try MirrorWire.clipboard(read), "an acknowledgement")
        XCTAssertNil(try MirrorWire.clipboard(read), "something for a keyboard that isn't there")
        XCTAssertEqual(try MirrorWire.clipboard(read), "héll")
        XCTAssertThrowsError(try MirrorWire.clipboard(read))
    }

    func testWhatTheMacSends() {
        // scrcpy's test_serialize_inject_touch_event, byte for byte.
        let place = MirrorControl.Place(x: 100, y: 200, width: 1080, height: 1920)
        XCTAssertEqual(Array(MirrorControl.touch(.down, pointer: 0x1234567887654321, at: place, pressure: 0xffff, actionButton: 1, buttons: 1)),
                       [2, 0, 0x12, 0x34, 0x56, 0x78, 0x87, 0x65, 0x43, 0x21, 0, 0, 0, 0x64, 0, 0, 0, 0xc8, 0x04, 0x38, 0x07, 0x80, 0xff, 0xff, 0, 0, 0, 1, 0, 0, 0, 1])
        // A finger: pressed while down or moving, lifted when up.
        XCTAssertEqual(Array(MirrorControl.touch(.move, at: place))[1..<10], [2, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe])
        XCTAssertEqual(Array(MirrorControl.touch(.up, at: place))[22..<24], [0, 0]); XCTAssertEqual(MirrorControl.touch(.up, at: place).count, 32)

        // scrcpy's test_serialize_set_clipboard.
        XCTAssertEqual(Array(MirrorControl.paste("hello, world!", sequence: 0x0102030405060708)),
                       [9, 1, 2, 3, 4, 5, 6, 7, 8, 1, 0, 0, 0, 0x0d] + Array("hello, world!".utf8))
        XCTAssertEqual(Array(MirrorControl.key(66, isDown: true, meta: 0x41)), [0, 0, 0, 0, 0, 66, 0, 0, 0, 0, 0, 0, 0, 0x41])
        XCTAssertEqual(Array(MirrorControl.key(66, isDown: false)), [0, 1, 0, 0, 0, 66, 0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(Array(MirrorControl.text("hé")), [1, 0, 0, 0, 3, 0x68, 0xC3, 0xA9])
        XCTAssertEqual(Array(MirrorControl.back(isDown: false)), [4, 1])
        XCTAssertEqual(Array(MirrorControl.copy()), [8, 1]); XCTAssertEqual(Array(MirrorControl.copy(cut: true)), [8, 2])
        XCTAssertEqual(Array(MirrorControl.fresh), [17])

        // One notch is a sixteenth of the most the phone takes, and more than that is held back.
        let scroll = Array(MirrorControl.scroll(at: place, dx: -1, dy: 40))
        XCTAssertEqual(scroll.count, 21); XCTAssertEqual(scroll[13..<17], [0xF8, 0x00, 0x7F, 0xFF])

        // Text is cut at 300 bytes, and never in the middle of a character.
        let long = Array(MirrorControl.text(String(repeating: "a", count: 299) + "é"))
        XCTAssertEqual(long.count, 5 + 299); XCTAssertEqual(long[1..<5], [0, 0, 0x01, 0x2B])
    }

    func testPicturesAreRepackedForTheDecoder() {
        let stream = Data([0, 0, 0, 1, 0x67, 1, 2, 0, 0, 0, 1, 0x68, 3, 0, 0, 1, 0x65, 4, 0, 5, 0, 0, 1, 0x41, 6])
        let units = H264.units(stream)
        XCTAssertEqual(units, [Data([0x67, 1, 2]), Data([0x68, 3]), Data([0x65, 4, 0, 5]), Data([0x41, 6])])
        XCTAssertEqual(units.map(H264.kind), [7, 8, 5, 1])
        // The settings travel apart from the pictures, each of which is given its length in front.
        XCTAssertEqual(Array(H264.lengthPrefixed(stream)), [0, 0, 0, 4, 0x65, 4, 0, 5, 0, 0, 0, 2, 0x41, 6])
        XCTAssertEqual(H264.units(Data([1, 2, 3])), []); XCTAssertEqual(H264.units(Data()), [])
        XCTAssertEqual(H264.units(Data([0, 0, 1, 0x65])), [Data([0x65])])
    }

    func testOnlyTheHelperScrcpyPublishedIsKept() {
        XCTAssertFalse(MirrorHelper.isGenuine(Data("something else".utf8)))
        XCTAssertEqual(MirrorHelper.sha256.count, 64)
        XCTAssertTrue(MirrorHelper.source.absoluteString.hasSuffix("/v\(MirrorHelper.version)/scrcpy-server-v\(MirrorHelper.version)"))
    }
}
