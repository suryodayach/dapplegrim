import Foundation

/// What the phone sends while its screen is mirrored.
public enum MirrorPacket: Equatable, Sendable {
    /// A new run of pictures begins, at this size. Turning the phone starts one.
    case session(width: Int, height: Int)
    /// What a decoder needs before any picture: the H.264 parameter sets.
    case config(Data)
    case frame(Data, pts: Int64, isKey: Bool)
}

public enum MirrorError: LocalizedError, Equatable {
    case ended
    case unexpected(String)
    public var errorDescription: String? {
        switch self {
        case .ended: "The phone stopped sending its screen."
        case .unexpected(let what): "The phone sent something Dapplegrim doesn’t understand (\(what))."
        }
    }
}

/// The byte layout scrcpy's server speaks, version 5.2. Everything is big-endian.
/// A different version of the server may arrange things differently, so the two are always changed together.
public enum MirrorWire {
    /// Reads exactly this many bytes, or throws when the stream has ended.
    public typealias Read = (Int) throws -> [UInt8]

    static func u32(_ b: [UInt8], _ at: Int) -> UInt32 { b[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } }

    /// The phone's name, which opens the first connection.
    public static func name(_ read: Read) throws -> String {
        String(decoding: try read(64).prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Only H.264 is asked for, and only that can be shown.
    public static func codec(_ read: Read) throws {
        let id = try read(4)
        guard id == Array("h264".utf8) else { throw MirrorError.unexpected("video kind \(String(decoding: id.filter { $0 > 31 }, as: UTF8.self))") }
    }

    public static func packet(_ read: Read) throws -> MirrorPacket {
        let head = try read(12)
        if head[0] & 0x80 != 0 { return .session(width: Int(u32(head, 4)), height: Int(u32(head, 8))) }
        let size = Int(u32(head, 8))
        // One picture of a phone's screen is far smaller. Anything else means the two sides have lost step.
        guard size <= 64 << 20 else { throw MirrorError.unexpected("a picture of \(size) bytes") }
        let body = Data(try read(size))
        if head[0] & 0x40 != 0 { return .config(body) }
        let pts = head[0..<8].reduce(Int64(0)) { $0 << 8 | Int64($1) } & (1 << 61 - 1)
        return .frame(body, pts: pts, isKey: head[0] & 0x20 != 0)
    }

    /// What comes back on the control connection. Only the phone's clipboard is of any use here.
    public static func clipboard(_ read: Read) throws -> String? {
        switch try read(1)[0] {
        case 0:
            let size = Int(u32(try read(4), 0))
            guard size <= 1 << 18 else { throw MirrorError.unexpected("a clipboard of \(size) bytes") }
            return String(decoding: try read(size), as: UTF8.self)
        case 1: _ = try read(8); return nil
        case 2: let head = try read(4); _ = try read(Int(head[2]) << 8 | Int(head[3])); return nil
        case let other: throw MirrorError.unexpected("message \(other)")
        }
    }
}

/// What the Mac sends to work the phone.
public enum MirrorControl {
    public enum Touch: UInt8, Sendable { case down = 0, up = 1, move = 2 }
    /// Where on the picture, and how large the picture is. The phone drops a touch meant for another size.
    public struct Place: Equatable, Sendable {
        public let x: Int, y: Int, width: Int, height: Int
        public init(x: Int, y: Int, width: Int, height: Int) { self.x = x; self.y = y; self.width = width; self.height = height }
        var bytes: [UInt8] { be(Int32(x)) + be(Int32(y)) + be(UInt16(clamping: width)) + be(UInt16(clamping: height)) }
    }
    /// The id scrcpy gives a touch that comes from no particular finger.
    static let finger = UInt64(bitPattern: -2)

    static func be<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }

    static func touch(_ action: Touch, pointer: UInt64, at p: Place, pressure: UInt16, actionButton: Int32 = 0, buttons: Int32 = 0) -> Data {
        Data([2, action.rawValue] + be(pointer) + p.bytes + be(pressure) + be(actionButton) + be(buttons))
    }
    public static func touch(_ action: Touch, at p: Place) -> Data { touch(action, pointer: finger, at: p, pressure: action == .up ? 0 : 0xffff) }

    /// Amounts are in notches of a mouse wheel, up to 16 either way.
    public static func scroll(at p: Place, dx: Double, dy: Double) -> Data {
        func fixed(_ v: Double) -> Int16 { Int16(max(-32768, min(32767, (max(-16, min(16, v)) * 2048).rounded()))) }
        return Data([3] + p.bytes + be(fixed(dx)) + be(fixed(dy)) + be(Int32(0)))
    }

    /// An Android key code, such as 66 for Enter. `meta` holds what is held down with it, such as Ctrl.
    public static func key(_ code: Int32, isDown: Bool, meta: Int32 = 0, repeats: Int32 = 0) -> Data {
        Data([0, isDown ? 0 : 1] + be(code) + be(repeats) + be(meta))
    }

    /// Typed text. The phone takes at most 300 bytes at a time.
    public static func text(_ s: String) -> Data {
        var bytes = Array(s.utf8.prefix(300))
        // Never half a character.
        while bytes.count < s.utf8.count, let last = bytes.last, last & 0xC0 == 0x80 { bytes.removeLast() }
        if bytes.count < s.utf8.count, let last = bytes.last, last >= 0xC0 { bytes.removeLast() }
        return Data([1] + be(UInt32(bytes.count)) + bytes)
    }

    /// Back, or wakes the screen when it is off.
    public static func back(isDown: Bool) -> Data { Data([4, isDown ? 0 : 1]) }

    /// Presses Copy or Cut on the phone, which then sends its clipboard.
    public static func copy(cut: Bool = false) -> Data { Data([8, cut ? 2 : 1]) }

    /// Puts text on the phone's clipboard and pastes it.
    public static func paste(_ text: String, sequence: UInt64 = 0) -> Data {
        let bytes = Array(text.utf8.prefix(1 << 18 - 14))
        return Data([9] + be(sequence) + [1] + be(UInt32(bytes.count)) + bytes)
    }

    /// Asks for a whole picture again, after one could not be shown.
    public static let fresh = Data([17])
}

/// H.264 as the phone's encoder writes it: units set apart by `00 00 01`. Apple's decoder wants each prefixed by its length.
public enum H264 {
    /// The units, without what sets them apart.
    public static func units(_ data: Data) -> [Data] {
        var found: [Data] = []
        data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            let n = b.count
            var start = -1, i = 0
            func close(_ end: Int) {
                // A longer mark, `00 00 00 01`, leaves its first zero at the end of the unit before it.
                guard start >= 0 else { return }
                var e = end
                while e > start, b[e - 1] == 0 { e -= 1 }
                if e > start { found.append(Data(b[start..<e])) }
            }
            while i + 2 < n {
                if b[i + 2] > 1 { i += 3 } else if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 { close(i); start = i + 3; i += 3 } else { i += 1 }
            }
            close(n)
        }
        return found
    }

    public static func kind(_ unit: Data) -> UInt8 { (unit.first ?? 0) & 0x1F }

    /// One picture for the decoder. Parameter sets are left out: they travel in the format instead.
    public static func lengthPrefixed(_ data: Data) -> Data {
        var out = Data(capacity: data.count + 16)
        for u in units(data) where kind(u) != 7 && kind(u) != 8 { out.append(contentsOf: MirrorControl.be(UInt32(u.count))); out.append(u) }
        return out
    }
}
