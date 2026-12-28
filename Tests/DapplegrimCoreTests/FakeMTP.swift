import Foundation
@testable import DapplegrimCore

/// A phone in memory that speaks MTP. Its answers arrive in odd-sized pieces, as they do over USB.
final class FakeMTP: MTPTransport, @unchecked Sendable {
    struct Node { var name: String, parent: UInt32, storage: UInt32 = 0x0001_0001, data: Data?, claimed: UInt64? = nil, thumb: Data? = nil }
    var nodes: [UInt32: Node] = [:]
    var storages: [(UInt32, String)] = [(0x0001_0001, "Internal shared storage")]
    var operations: Set<UInt16> = [0x95C1, 0x9805, 0x101B]
    var refuses: Set<UInt16> = []
    var piece = 7
    /// The cable comes out after this many more reads.
    var readsLeft = Int.max
    /// Sent before anything else, as if an earlier run had stopped halfway.
    var leftovers = Data()
    private(set) var log: [UInt16] = [], closed = 0, opened = 0
    private var out = Data()

    func connect() -> FakeMTP { opened += 1; out = leftovers; leftovers = Data(); return self }
    @discardableResult func add(_ h: UInt32, _ name: String, in parent: UInt32 = 0, _ data: Data? = nil, storage: UInt32 = 0x0001_0001) -> UInt32 {
        nodes[h] = Node(name: name, parent: parent, storage: storage, data: data); return h
    }

    static func message(_ type: UInt16, _ code: UInt16, _ t: UInt32, _ body: Data = Data()) -> Data {
        var d = Data(); d.add(UInt32(12 + body.count)); d.add(type); d.add(code); d.add(t); return d + body
    }
    private static func text(_ s: String) -> Data {
        var d = Data(); if s.isEmpty { d.add(UInt8(0)); return d }
        d.add(UInt8(s.utf16.count + 1)); s.utf16.forEach { d.add($0) }; d.add(UInt16(0)); return d
    }
    private static func list(_ v: [UInt32]) -> Data { var d = Data(); d.add(UInt32(v.count)); v.forEach { d.add($0) }; return d }

    func read() throws -> Data {
        guard readsLeft > 0 else { throw MTPError.broken("unplugged") }
        readsLeft -= 1
        defer { out = Data(out.dropFirst(piece)) }
        return Data(out.prefix(piece))
    }
    func close() { closed += 1 }

    func write(_ data: Data) throws {
        guard readsLeft > 0 else { throw MTPError.broken("unplugged") }
        var r = MTPReader(data)
        let length = try r.u32(); try r.skip(2); let code = try r.u16(), t = try r.u32()
        let p = try (0..<(Int(length) - 12) / 4).map { _ in try r.u32() }
        log.append(code)
        let (status, body) = answer(code, p)
        if let body { out += Self.message(2, code, t, body) }
        out += Self.message(3, status, t)
    }

    private func answer(_ code: UInt16, _ p: [UInt32]) -> (UInt16, Data?) {
        if refuses.contains(code) { return (0x2002, nil) }
        let bad: (UInt16, Data?) = (0x2009, nil)
        switch code {
        case 0x1002, 0x1003: return (0x2001, nil)
        case 0x1001:
            var d = Data(count: 8); d += Self.text("android.com"); d.add(UInt16(0)); d.add(UInt32(operations.count)); operations.forEach { d.add($0) }
            return (0x2001, d)
        case 0x1004: return (0x2001, Self.list(storages.map(\.0)))
        case 0x1005: return (0x2001, Data(count: 26) + Self.text(storages.first { $0.0 == p[0] }?.1 ?? "") + Self.text(""))
        case 0x1007: return (0x2001, Self.list(children(p[2] == .max ? 0 : p[2], p[0])))
        case 0x1008:
            guard let n = nodes[p[0]] else { return bad }
            let size = n.claimed ?? UInt64(n.data?.count ?? 0)
            var d = Data(); d.add(n.storage); d.add(UInt16(n.data == nil ? 0x3001 : 0x3000)); d.add(UInt16(0)); d.add(UInt32(clamping: size)); d += Data(count: 40)
            return (0x2001, d + Self.text(n.name) + Self.text("") + Self.text("20261225T101112") + Self.text(""))
        case 0x9805:
            guard nodes[p[0]] != nil else { return bad }
            // Like the phones that refuse to give every detail at once.
            guard p[2] != .max else { return (0xA801, nil) }
            let all = p[4] == 0 ? [p[0]] : [p[0]] + children(p[0], nil)
            var d = Data(); d.add(UInt32(all.count))
            for h in all {
                let n = nodes[h]!, prop = UInt16(p[2]); d.add(h); d.add(prop)
                switch prop {
                case 0xDC02: d.add(UInt16(4)); d.add(UInt16(n.data == nil ? 0x3001 : 0x3000))
                case 0xDC04: d.add(UInt16(8)); d.add(n.claimed ?? UInt64(n.data?.count ?? 0))
                case 0xDC07: d.add(UInt16(0xFFFF)); d += Self.text(n.name)
                default: d.add(UInt16(0xFFFF)); d += Self.text("20261225T101112")
                }
            }
            return (0x2001, d)
        case 0x100A:
            guard let n = nodes[p[0]] else { return bad }
            return n.thumb.map { (0x2001, $0) } ?? (0x2010, nil)
        case 0x95C1, 0x101B:
            guard let data = nodes[p[0]]?.data else { return bad }
            let from = code == 0x95C1 ? Int(p[1]) | Int(p[2]) << 32 : Int(p[1]), count = Int(p.last!)
            return (0x2001, from < data.count ? data.subdata(in: from..<min(from + count, data.count)) : Data())
        default: return (0x2005, nil)
        }
    }
    private func children(_ parent: UInt32, _ storage: UInt32?) -> [UInt32] {
        nodes.filter { $0.value.parent == parent && (storage == nil || $0.value.storage == storage) }.map(\.key).sorted()
    }
}
