import Foundation

/// Carries bytes to and from a phone. Tests use one that needs no cable.
protocol MTPTransport: AnyObject {
    /// How long to wait for the phone to say something, in seconds.
    var patience: TimeInterval { get set }
    func write(_ data: Data) throws
    /// Marks the end of what was sent, for a message that fits its packets exactly.
    func endWrite(total: Int) throws
    /// The next bytes the phone sends. Can be empty, which ends a message that fits its packets exactly.
    func read() throws -> Data
    func close()
}

/// A conversation with one phone. It handles one request at a time, so only `MTPLink` may use it.
final class MTPSession {
    struct Object {
        let handle: UInt32
        var name = "", isFolder = false, size: UInt64 = 0, modified = Date.distantPast
    }
    struct Storage { let id: UInt32, total: UInt64, free: UInt64, name: String }

    let id = UUID()
    /// Handles found so far, by path. They mean nothing in another session.
    var known: [String: (handle: UInt32, storage: UInt32)] = [:]
    private let transport: MTPTransport
    private var transaction: UInt32 = 0
    /// A multiple of every USB packet size.
    private static let block = 16384
    private var rest = Data()
    private var supported: Set<UInt16> = []
    /// The time zone the phone tells its dates in. The Mac's, until `learnZone` finds otherwise.
    private(set) var zone = TimeZone.current
    /// Whether to find that out. Not while a test counts what is asked of the phone.
    var learnsZone = false
    private var knowsZone = false
    static let clockEnding = ".clock"

    init(_ transport: MTPTransport) throws {
        self.transport = transport
        do {
            do { _ = try ask(MTPCode.openSession, [1]) } catch MTPError.refused(MTPCode.alreadyOpen) {}
            var r = MTPReader(try ask(MTPCode.deviceInfo))
            try r.skip(8); _ = try r.string(); try r.skip(2)
            supported = Set(try r.shortList())
        } catch { transport.close(); throw error }
    }

    /// Without `politely`, nothing is sent first. A phone that has stopped answering would only cause a wait.
    func close(politely: Bool) {
        if politely { _ = try? ask(MTPCode.closeSession) }
        transport.close()
    }

    // MARK: Requests

    func ask(_ code: UInt16, _ values: [UInt32] = []) throws -> Data { try request(code, values).data }

    /// `next` hands over `length` bytes to send, a piece at a time.
    private func request(_ code: UInt16, _ values: [UInt32], length: Int? = nil, next: () throws -> Data = { Data() }) throws -> (data: Data, values: [UInt32]) {
        let mine = transaction
        transaction += 1
        var request = Data()
        request.add(UInt32(12 + values.count * 4)); request.add(UInt16(1)); request.add(code); request.add(mine)
        values.forEach { request.add($0) }
        try transport.write(request)
        var failure: Error?
        if let length {
            var piece = Data(), left = length
            piece.add(UInt32(12 + length)); piece.add(UInt16(2)); piece.add(code); piece.add(mine)
            while left > 0 {
                var more = Data()
                if failure == nil {
                    do { more = try next() } catch { failure = error }
                    if failure == nil, more.isEmpty || more.count > left { failure = ADBError.failed("The file changed while it was being sent.") }
                }
                // The phone waits for all of it, so a file that can't be read any more is made up with zeros and then thrown away.
                if failure != nil { more = Data(count: min(left, 1 << 20)) }
                left -= more.count
                piece.append(more)
                // Anything but full packets would look like the end.
                let whole = piece.count / Self.block * Self.block
                if left > 0, whole > 0 { try transport.write(piece.prefix(whole)); piece = Data(piece.dropFirst(whole)) }
            }
            if !piece.isEmpty { try transport.write(piece) }
            try transport.endWrite(total: 12 + length)
        }
        var answer = Data()
        while true {
            let m = try message()
            // Whatever is left of a request that an earlier run of the app never finished reading.
            guard m.transaction == mine else { continue }
            switch m.type {
            case 2: answer = m.body
            case 3:
                guard m.code == MTPCode.ok else { throw MTPError.refused(m.code) }
                if let failure { throw failure }
                var r = MTPReader(m.body)
                return (answer, try (0..<m.body.count / 4).map { _ in try r.u32() })
            default: throw MTPError.broken("unexpected message \(m.type)")
            }
        }
    }

    private func message() throws -> (type: UInt16, code: UInt16, transaction: UInt32, body: Data) {
        var data = rest
        rest = Data()
        func fill(to n: Int) throws {
            var empty = 0
            while data.count < n {
                let more = try transport.read()
                empty = more.isEmpty ? empty + 1 : 0
                guard empty < 3 else { throw MTPError.broken("message cut short") }
                data.append(more)
            }
        }
        try fill(to: 12)
        var r = MTPReader(data.prefix(12))
        let length = Int(try r.u32()), type = try r.u16(), code = try r.u16(), transaction = try r.u32()
        // Files are read in pieces, so nothing real comes close to this.
        guard (12...(256 << 20)).contains(length), (1...4).contains(type) else { throw MTPError.broken("not a message") }
        try fill(to: length)
        rest = Data(data.dropFirst(length))
        return (type, code, transaction, Data(data.prefix(length).dropFirst(12)))
    }

    // MARK: What is on the phone

    func storages() throws -> [Storage] {
        var r = MTPReader(try ask(MTPCode.storageIDs))
        return try r.list().map { id in
            var info = MTPReader(try ask(MTPCode.storageInfo, [id]))
            try info.skip(6)
            let total = try info.u64()
            let free = try info.u64()
            try info.skip(4)
            return Storage(id: id, total: total, free: free, name: try info.string())
        }
    }

    /// Everything in a folder, or at the top of the storage when `folder` is nil.
    func children(of folder: UInt32?, storage: UInt32) throws -> [Object] {
        if let folder, supported.contains(MTPCode.propList) {
            do { return try properties(folder).filter { $0.handle != folder } } catch MTPError.refused(let code) where code != MTPCode.badHandle {}
        }
        var r = MTPReader(try ask(MTPCode.handles, [storage, 0, folder ?? 0xFFFF_FFFF]))
        return try r.list().compactMap { handle in
            // One that was deleted since the list was made.
            do { return try object(handle) } catch MTPError.refused(MTPCode.badHandle) { return nil }
        }
    }

    func object(_ handle: UInt32) throws -> Object { try describe(handle).object }

    /// With its date as the phone wrote it.
    private func describe(_ handle: UInt32) throws -> (object: Object, date: String) {
        var r = MTPReader(try ask(MTPCode.objectInfo, [handle]))
        var o = Object(handle: handle)
        try r.skip(4)
        o.isFolder = try r.u16() == MTPCode.folder
        try r.skip(2)
        let size = try r.u32()
        o.size = UInt64(size)
        try r.skip(40)
        o.name = try r.string(); _ = try r.string()
        let date = try r.string()
        o.modified = MTPDate.parse(date, zone: zone) ?? .distantPast
        // This number has no room for 4 GB or more.
        if size == .max {
            try property(MTPCode.size, of: handle, depth: 0) { h, value in if h == handle, case .number(let n) = value { o.size = n } }
        }
        return (o, date)
    }

    /// A phone gives dates as its own clock shows them, with nothing to say which time zone that is. Read in
    /// the Mac's zone, they are wrong by the difference whenever the two are set apart, which near a border a
    /// phone can do by itself. A folder made this instant carries the phone's idea of now, and that against the
    /// Mac's gives the zone. The folder is removed at once.
    func learnZone(in storage: UInt32, now: Date = .now) throws {
        guard learnsZone, !knowsZone else { return }
        do {
            let handle = try create(ADB.tempPrefix + UUID().uuidString + Self.clockEnding, isFolder: true, in: nil, storage: storage)
            defer { try? delete(handle) }
            let text = try describe(handle).date
            knowsZone = true
            // A date that names its zone needs no help, and one that can't be read gives none.
            guard text.wholeMatch(of: #/\d{8}T\d{6}(\.\d+)?/#) != nil, let shown = MTPDate.parse(text, zone: TimeZone(secondsFromGMT: 0)!) else { return }
            // Zones are quarter hours apart, so clocks that disagree by a few minutes still give the right one.
            let ahead = Int((shown.timeIntervalSince(now) / 900).rounded()) * 900
            // The same as the Mac's: its zone is kept, because it also knows when the clocks change.
            guard abs(ahead) <= 14 * 3600, ahead != zone.secondsFromGMT(for: now), let found = TimeZone(secondsFromGMT: ahead) else { return }
            zone = found
        } catch let error as MTPError {
            if case .broken = error { throw error }
            // A phone that won't have a folder made keeps the Mac's zone, as before.
            knowsZone = true
        }
    }

    /// One question per detail for the whole folder. Asking about each file takes ten times as long,
    /// and some phones refuse to give every detail at once.
    private func properties(_ folder: UInt32) throws -> [Object] {
        var found: [UInt32: Object] = [:], order: [UInt32] = []
        for code in [MTPCode.format, MTPCode.name, MTPCode.size, MTPCode.modified] {
            try property(code, of: folder, depth: 1) { h, value in
                if code == MTPCode.format { found[h] = Object(handle: h); order.append(h) }
                switch (code, value) {
                case (MTPCode.format, .number(let n)): found[h]?.isFolder = n == MTPCode.folder
                case (MTPCode.name, .text(let s)): found[h]?.name = s
                case (MTPCode.size, .number(let n)): found[h]?.size = n
                case (MTPCode.modified, .text(let s)): found[h]?.modified = MTPDate.parse(s, zone: zone) ?? .distantPast
                default: break
                }
            }
        }
        return order.compactMap { found[$0] }
    }

    private func property(_ code: UInt16, of handle: UInt32, depth: UInt32, _ each: (UInt32, MTPReader.Value) -> Void) throws {
        var r = MTPReader(try ask(MTPCode.propList, [handle, 0, UInt32(code), 0, depth]))
        for _ in 0..<(try r.u32()) {
            let h = try r.u32(), property = try r.u16(), value = try r.value(type: try r.u16())
            if property == code { each(h, value) }
        }
    }

    func thumbnail(_ handle: UInt32) throws -> Data { try ask(MTPCode.thumb, [handle]) }

    /// Part of a file. Reading in pieces lets other requests in between, and lets a copy stop at once.
    func read(_ handle: UInt32, from offset: UInt64, count: UInt32) throws -> Data {
        let low = UInt32(truncatingIfNeeded: offset), high = UInt32(offset >> 32)
        if supported.contains(MTPCode.partial64) { return try ask(MTPCode.partial64, [handle, low, high, count]) }
        guard high == 0 else { throw ADBError.failed("This phone can’t send files over 4 GB this way.") }
        return try ask(MTPCode.partial, [handle, low, count])
    }

    // MARK: Changing what is on the phone

    /// Makes a folder, or gets ready for a file whose contents must follow at once.
    func create(_ name: String, isFolder: Bool, size: Int = 0, modified: Date? = nil, in parent: UInt32?, storage: UInt32) throws -> UInt32 {
        var info = Data()
        info.add(storage); info.add(isFolder ? MTPCode.folder : MTPCode.file); info.add(UInt16(0)); info.add(UInt32(size))
        info += Data(count: 26)
        info.add(parent ?? 0); info.add(UInt16(isFolder ? 1 : 0)); info += Data(count: 8)
        info.add(name); info.add(""); info.add(modified.map { MTPDate.text($0, zone: zone) } ?? ""); info.add("")
        let made = try request(MTPCode.newObject, [storage, parent ?? 0xFFFF_FFFF], length: info.count) { info }.values
        guard made.count >= 3 else { throw MTPError.broken("no handle for the new file") }
        return made[2]
    }

    /// The contents of the file just created, all in one go.
    func fill(length: Int, _ next: () throws -> Data) throws { _ = try request(MTPCode.contents, [], length: length, next: next) }

    /// Whether a file can be written piece by piece, with other requests in between.
    var writesInPieces: Bool { supported.isSuperset(of: [MTPCode.writePartial, MTPCode.beginEdit, MTPCode.endEdit]) }
    func beginEdit(_ handle: UInt32) throws { _ = try ask(MTPCode.beginEdit, [handle]) }
    func endEdit(_ handle: UInt32) throws { _ = try ask(MTPCode.endEdit, [handle]) }
    func write(_ data: Data, to handle: UInt32, at offset: UInt64) throws {
        _ = try request(MTPCode.writePartial, [handle, UInt32(truncatingIfNeeded: offset), UInt32(offset >> 32), UInt32(data.count)], length: data.count) { data }
    }

    func rename(_ handle: UInt32, to name: String) throws {
        var text = Data()
        text.add(name)
        _ = try request(MTPCode.setProperty, [handle, UInt32(MTPCode.name)], length: text.count) { text }
    }

    var canMove: Bool { supported.contains(MTPCode.move) }
    /// A folder goes with everything in it. To another storage the phone copies it all before it answers.
    func move(_ handle: UInt32, to parent: UInt32?, storage: UInt32, isFar: Bool) throws {
        let usual = transport.patience
        // To another storage the phone copies everything before it answers, which can take an hour for a big camera folder.
        if isFar { transport.patience = 7200 }
        defer { transport.patience = usual }
        // Unlike elsewhere, the top of a storage is 0 here.
        _ = try ask(MTPCode.move, [handle, storage, parent ?? 0])
    }

    /// A folder goes with everything in it.
    func delete(_ handle: UInt32) throws { _ = try ask(MTPCode.delete, [handle, 0]) }
}

/// Puts requests to a phone in line, and connects again after a problem.
final class MTPLink: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.dapplegrim.mtp", qos: .userInitiated)
    private let connect: () throws -> MTPTransport
    private var session: MTPSession?
    private var isClosed = false
    private let learnsZone: Bool

    init(learnsZone: Bool = false, _ connect: @escaping () throws -> MTPTransport) { self.connect = connect; self.learnsZone = learnsZone }

    /// `id` is for work that goes on from an earlier request, whose handles only that session knows.
    func run<T: Sendable>(in id: UUID? = nil, _ work: @escaping @Sendable (MTPSession) throws -> T) async throws -> T {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { c in
            queue.async { c.resume(with: Result { try self.perform(id, work) }) }
        }
    }

    private func perform<T>(_ id: UUID?, _ work: (MTPSession) throws -> T) throws -> T {
        guard !isClosed, id == nil || session?.id == id else { throw MTPError.broken("disconnected") }
        let isNew = session == nil
        let s = try session ?? MTPSession(connect())
        if isNew { s.learnsZone = learnsZone }
        session = s
        do { return try work(s) } catch let error as MTPError {
            guard case .broken = error else { throw error }
            s.close(politely: false)
            session = nil
            // The phone may have restarted its side since last time.
            guard id == nil, !isNew else { throw error }
            return try perform(nil, work)
        }
    }

    func close() async {
        await withCheckedContinuation { c in
            queue.async {
                self.isClosed = true
                self.session?.close(politely: true)
                self.session = nil
                c.resume()
            }
        }
    }
}
