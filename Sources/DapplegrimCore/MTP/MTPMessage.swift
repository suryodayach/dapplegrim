import Foundation

enum MTPError: Error, Equatable {
    /// The phone understood, and said no.
    case refused(UInt16)
    /// The answer made no sense or never came, so nothing more can be read safely.
    case broken(String)

    static let badHandle = MTPError.refused(MTPCode.badHandle)
}

enum MTPCode {
    static let deviceInfo: UInt16 = 0x1001, openSession: UInt16 = 0x1002, closeSession: UInt16 = 0x1003
    static let storageIDs: UInt16 = 0x1004, storageInfo: UInt16 = 0x1005, handles: UInt16 = 0x1007, objectInfo: UInt16 = 0x1008
    static let thumb: UInt16 = 0x100A, partial: UInt16 = 0x101B, partial64: UInt16 = 0x95C1, propList: UInt16 = 0x9805
    static let delete: UInt16 = 0x100B, newObject: UInt16 = 0x100C, contents: UInt16 = 0x100D, move: UInt16 = 0x1019, setProperty: UInt16 = 0x9804
    static let writePartial: UInt16 = 0x95C2, beginEdit: UInt16 = 0x95C4, endEdit: UInt16 = 0x95C5
    static let ok: UInt16 = 0x2001, alreadyOpen: UInt16 = 0x201E, badHandle: UInt16 = 0x2009, full: UInt16 = 0x200C
    static let folder: UInt16 = 0x3001, file: UInt16 = 0x3000
    static let format: UInt16 = 0xDC02, size: UInt16 = 0xDC04, name: UInt16 = 0xDC07, modified: UInt16 = 0xDC09
}

/// Reads the numbers and text in a phone's answer. Never past the end, whatever the phone claims.
struct MTPReader {
    private let bytes: [UInt8]
    private(set) var at = 0
    init(_ data: Data) { bytes = [UInt8](data) }

    mutating func skip(_ n: Int) throws {
        guard n >= 0, n <= bytes.count - at else { throw MTPError.broken("answer too short") }
        at += n
    }
    private mutating func number(_ n: Int) throws -> UInt64 {
        let start = at
        try skip(n)
        return bytes[start..<at].reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
    mutating func u8() throws -> Int { Int(try number(1)) }
    mutating func u16() throws -> UInt16 { UInt16(try number(2)) }
    mutating func u32() throws -> UInt32 { UInt32(try number(4)) }
    mutating func u64() throws -> UInt64 { try number(8) }

    mutating func string() throws -> String {
        var units: [UInt16] = []
        for _ in 0..<(try u8()) { units.append(try u16()) }
        if units.last == 0 { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }
    mutating func list() throws -> [UInt32] {
        let n = Int(try u32())
        guard n <= (bytes.count - at) / 4 else { throw MTPError.broken("answer too short") }
        return try (0..<n).map { _ in try u32() }
    }
    mutating func shortList() throws -> [UInt16] {
        let n = Int(try u32())
        guard n <= (bytes.count - at) / 2 else { throw MTPError.broken("answer too short") }
        return try (0..<n).map { _ in try u16() }
    }

    enum Value { case number(UInt64), text(String), other }
    mutating func value(type: UInt16) throws -> Value {
        func width(_ t: UInt16) throws -> Int {
            guard (1...10).contains(t) else { throw MTPError.broken("unknown type \(t)") }
            return 1 << ((Int(t) - 1) / 2)
        }
        if type == 0xFFFF { return .text(try string()) }
        if type & 0x4000 != 0 {
            let n = Int(try u32())
            try skip(n * (try width(type & 0x3FFF)))
            return .other
        }
        let w = try width(type)
        if w > 8 { try skip(w); return .other }
        return .number(try number(w))
    }
}

extension Data {
    mutating func add(_ v: some FixedWidthInteger) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    /// Names have to fit in 254 units, which is checked before anything is sent.
    mutating func add(_ s: String) {
        add(UInt8(s.isEmpty ? 0 : s.utf16.count + 1))
        if !s.isEmpty { s.utf16.forEach { add($0) }; add(UInt16(0)) }
    }
}

enum MTPDate {
    static func text(_ d: Date, zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        return String(format: "%04d%02d%02dT%02d%02d%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    /// Such as 20261228T131800, in the phone's own time unless a zone follows.
    static func parse(_ s: String, zone: TimeZone = .current) -> Date? {
        guard let m = s.wholeMatch(of: #/(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)(?:\.\d+)?(Z|[+-]\d{4})?/#) else { return nil }
        var c = DateComponents(year: Int(m.1), month: Int(m.2), day: Int(m.3), hour: Int(m.4), minute: Int(m.5), second: Int(m.6))
        c.timeZone = zone
        if let z = m.7 {
            let n = Int(z.dropFirst()) ?? 0, seconds = (n / 100 * 60 + n % 100) * 60
            c.timeZone = TimeZone(secondsFromGMT: z.hasPrefix("-") ? -seconds : seconds)
        }
        return Calendar(identifier: .gregorian).date(from: c)
    }
}
