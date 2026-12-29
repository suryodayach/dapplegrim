import Foundation
@testable import DapplegrimCore

/// A phone in memory that speaks MTP. Its answers arrive in odd-sized pieces, as they do over USB.
final class FakeMTP: MTPTransport, @unchecked Sendable {
    struct Node { var name: String, parent: UInt32, storage: UInt32 = 0x0001_0001, data: Data?, claimed: UInt64? = nil, thumb: Data? = nil, made: Date? = nil, dated: String? = nil }
    /// The zone this phone's clock is set to. What is made on it then carries the time it was made, as that clock shows it.
    var zone: TimeZone?
    /// Added to every date, for a phone that names the zone itself.
    var dateEnding = ""
    /// Every name that was ever made, also those removed again.
    private(set) var everMade: [String] = []
    var nodes: [UInt32: Node] = [:]
    var storages: [(UInt32, String)] = [(0x0001_0001, "Internal shared storage")]
    var operations: Set<UInt16> = [0x95C1, 0x9805, 0x101B, 0x9804, 0x95C2, 0x95C4, 0x95C5, 0x1019]
    var patience: TimeInterval = 30
    /// How long the app was ready to wait for each move.
    private(set) var waits: [TimeInterval] = []
    var free: UInt64 = 1 << 40
    /// Renaming to these is refused.
    var refusedNames: Set<String> = []
    private var pending: (code: UInt16, t: UInt32, p: [UInt32])?, incoming = Data(), created: UInt32 = 0, nextHandle: UInt32 = 1000, editing: Set<UInt32> = []
    var refuses: Set<UInt16> = []
    var piece = 7
    private(set) var sizes: [Int] = []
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
        if let job = pending {
            incoming += data
            sizes.append(data.count)
            var h = MTPReader(incoming)
            let length = Int(try h.u32())
            guard incoming.count >= length else {
                // The real thing stops answering for good.
                if data.count % 512 != 0 { readsLeft = 0 }
                return
            }
            pending = nil
            let (status, values) = receive(job.code, job.p, Data(incoming.prefix(length).dropFirst(12)))
            incoming = Data()
            out += Self.message(3, status, job.t, values.reduce(into: Data()) { $0.add($1) })
            return
        }
        var r = MTPReader(data)
        let length = try r.u32(); try r.skip(2); let code = try r.u16(), t = try r.u32()
        let p = try (0..<(Int(length) - 12) / 4).map { _ in try r.u32() }
        log.append(code)
        if [0x100C, 0x100D, 0x9804, 0x95C2].contains(code), !refuses.contains(code) { pending = (code, t, p); return }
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
        case 0x1005: return (0x2001, Data(count: 6) + withUnsafeBytes(of: UInt64(2 << 40).littleEndian) { Data($0) } + withUnsafeBytes(of: free.littleEndian) { Data($0) } + Data(count: 4) + Self.text(storages.first { $0.0 == p[0] }?.1 ?? "") + Self.text(""))
        case 0x1007: return (0x2001, Self.list(children(p[2] == .max ? 0 : p[2], p[0])))
        case 0x1008:
            guard let n = nodes[p[0]] else { return bad }
            let size = n.claimed ?? UInt64(n.data?.count ?? 0)
            var d = Data(); d.add(n.storage); d.add(UInt16(n.data == nil ? 0x3001 : 0x3000)); d.add(UInt16(0)); d.add(UInt32(clamping: size)); d += Data(count: 40)
            let date = zone.flatMap { z in n.made.map { MTPDate.text($0, zone: z) } } ?? "20261225T101112"
            return (0x2001, d + Self.text(n.name) + Self.text("") + Self.text(date + dateEnding) + Self.text(""))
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
                default: d.add(UInt16(0xFFFF)); d += Self.text("20261225T101112" + dateEnding)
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
        case 0x100B:
            guard nodes[p[0]] != nil else { return bad }
            remove(p[0]); return (0x2001, nil)
        case 0x1019:
            waits.append(patience)
            guard let n = nodes[p[0]], p[2] == 0 || (nodes[p[2]] != nil && nodes[p[2]]!.data == nil) else { return bad }
            guard !children(p[2], p[1]).contains(where: { nodes[$0]!.name == n.name }) else { return (0x2002, nil) }
            nodes[p[0]]!.parent = p[2]; restore(p[0], to: p[1]); return (0x2001, nil)
        case 0x95C4: editing.insert(p[0]); return (nodes[p[0]] == nil ? 0x2009 : 0x2001, nil)
        case 0x95C5: return (editing.remove(p[0]) == nil ? 0x2002 : 0x2001, nil)
        default: return (0x2005, nil)
        }
    }
    private func restore(_ h: UInt32, to storage: UInt32) { nodes[h]!.storage = storage; children(h, nil).forEach { restore($0, to: storage) } }
    private func remove(_ h: UInt32) { children(h, nil).forEach(remove); nodes[h] = nil }

    private func receive(_ code: UInt16, _ p: [UInt32], _ data: Data) -> (UInt16, [UInt32]) {
        var r = MTPReader(data)
        switch code {
        case 0x100C:
            guard (try? r.skip(4)) != nil, let format = try? r.u16(), (try? r.skip(46)) != nil, let name = try? r.string() else { return (0x2002, []) }
            let parent = p[1] == .max ? 0 : p[1]
            // Android refuses a name that is taken.
            guard !children(parent, p[0]).contains(where: { nodes[$0]!.name == name }) else { return (0x2002, []) }
            created = nextHandle; nextHandle += 1
            _ = try? r.string()
            nodes[created] = Node(name: name, parent: parent, storage: p[0], data: format == 0x3001 ? nil : Data(), made: .now, dated: try? r.string())
            everMade.append(name)
            return (0x2001, [p[0], parent, created])
        case 0x100D: nodes[created]?.data = data; return (0x2001, [])
        case 0x95C2:
            guard editing.contains(p[0]), let old = nodes[p[0]]?.data, old.count == Int(p[1]) | Int(p[2]) << 32, data.count == Int(p[3]) else { return (0x2002, []) }
            nodes[p[0]]!.data = old + data; return (0x2001, [p[3]])
        default:
            guard let n = nodes[p[0]], let name = try? r.string() else { return (0x2009, []) }
            guard !refusedNames.contains(name), !children(n.parent, n.storage).contains(where: { nodes[$0]!.name == name }) else { return (0x2002, []) }
            nodes[p[0]]!.name = name; return (0x2001, [])
        }
    }
    func endWrite(total: Int) throws {}
    /// Every file and folder, such as "Download/a.txt=5".
    var tree: [String] {
        nodes.map { h, n in
            var path = n.name, up = n.parent
            while let x = nodes[up] { path = x.name + "/" + path; up = x.parent }
            return path + (n.data.map { "=\($0.count)" } ?? "/")
        }.sorted()
    }
    private func children(_ parent: UInt32, _ storage: UInt32?) -> [UInt32] {
        nodes.filter { $0.value.parent == parent && (storage == nil || $0.value.storage == storage) }.map(\.key).sorted()
    }
}
