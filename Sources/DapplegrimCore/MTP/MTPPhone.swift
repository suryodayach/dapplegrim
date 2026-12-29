import Foundation

/// One phone reached through its File transfer mode, without USB debugging.
/// Folders have the same paths as with adb, so the rest of the app can't tell the difference.
public final class MTPPhone: PhoneFiles {
    static let home = "/sdcard"
    /// Small enough that opening a folder never waits long behind a big copy.
    static let piece: UInt32 = 4 << 20
    private let link: MTPLink

    public convenience init(serial: String) { self.init(MTPLink(learnsZone: true) { try MTPUSB(serial: serial) }) }
    init(_ link: MTPLink) { self.link = link }

    /// Lets go of the phone, so other apps can use it.
    public func close() async { await link.close() }

    private func ask<T: Sendable>(in id: UUID? = nil, _ work: @escaping @Sendable (MTPSession) throws -> T) async throws -> T {
        do { return try await link.run(in: id, work) } catch let error as MTPError {
            switch error {
            case .badHandle: throw ADBError.failed("That file or folder is no longer on the phone.")
            case .refused(MTPCode.full): throw ADBError.failed("The phone’s storage is full.")
            case .refused: throw ADBError.failed("The phone refused. Unlock it and try again.")
            case .broken: throw ADBError.failed("The phone stopped responding. Unlock it, and check that its USB mode is still File transfer. If that doesn’t help, unplug it and plug it back in.")
            }
        }
    }

    // MARK: Finding files

    /// The top folder of each storage. Internal storage comes first.
    private static func roots(_ s: MTPSession) throws -> [(path: String, storage: UInt32)] {
        let all = try s.storages()
        guard !all.isEmpty else { throw ADBError.locked }
        // Android always gives internal storage this number.
        let main = all.first { $0.id == 0x0001_0001 } ?? all[0]
        // Before any date is read. The storages are only there once the phone is unlocked, so not sooner.
        try s.learnZone(in: main.id)
        var roots = [(home, main.id)]
        for x in all where x.id != main.id {
            let name = x.name.isEmpty ? "SD card" : x.name.replacingOccurrences(of: "/", with: "-")
            roots.append(("/storage/" + Parse.uniqueName(name) { n in roots.contains { $0.0 == "/storage/" + n } }, x.id))
        }
        return roots
    }

    private static func list(_ s: MTPSession, _ dir: String) throws -> [(file: RemoteFile, handle: UInt32)] {
        let place = try locate(s, dir)
        return try s.children(of: place.handle, storage: place.storage).compactMap { o in
            // A name from the phone must never lead outside its own folder.
            guard Parse.isValidName(o.name) else { return nil }
            // What finding the phone's time zone left behind, when the cable came out at that very moment.
            if o.isFolder, o.name.hasPrefix(ADB.tempPrefix), o.name.hasSuffix(MTPSession.clockEnding) { try? s.delete(o.handle); return nil }
            let path = Parse.join(dir, o.name)
            s.known[path] = (o.handle, place.storage)
            return (RemoteFile(path: path, isDirectory: o.isFolder, size: Int64(clamping: o.size), modified: o.modified), o.handle)
        }
    }

    /// The handle is nil for the top of a storage.
    private static func locate(_ s: MTPSession, _ path: String) throws -> (handle: UInt32?, storage: UInt32) {
        if let k = s.known[path] { return (k.handle, k.storage) }
        if let root = try roots(s).first(where: { $0.path == path }) { return (nil, root.storage) }
        let parent = (path as NSString).deletingLastPathComponent
        guard parent.count > 1, parent != path else { throw MTPError.badHandle }
        let files = try list(s, parent)
        guard let hit = files.first(where: { $0.file.path == path }) ?? files.first(where: { $0.file.path.lowercased() == path.lowercased() }),
              let k = s.known[hit.file.path] else { throw MTPError.badHandle }
        return (k.handle, k.storage)
    }

    /// Runs again with a fresh look at the phone when something has moved since the last one.
    private static func fresh<T>(_ s: MTPSession, _ work: () throws -> T) throws -> T {
        do { return try work() } catch MTPError.refused(MTPCode.badHandle) { s.known = [:]; return try work() }
    }

    public func list(_ dir: String) async throws -> [RemoteFile] {
        try await ask { s in try Self.fresh(s) { try Self.list(s, dir).map(\.file) } }.filter { !$0.name.hasPrefix(ADB.tempPrefix) }
    }

    public func existing(_ dirs: [String]) async throws -> [String] {
        try await ask { s in
            try dirs.filter { do { _ = try Self.locate(s, $0); return true } catch MTPError.refused(MTPCode.badHandle) { return false } }
        }
    }

    public func removableVolumes() async throws -> [String] { try await ask { s in try Self.roots(s).dropFirst().map(\.path) } }

    public func space() async throws -> StorageSpace? {
        try await ask { s in
            guard let main = try Self.roots(s).first?.storage, let x = try s.storages().first(where: { $0.id == main }) else { return nil }
            return StorageSpace(total: Int64(clamping: x.total), free: Int64(clamping: x.free))
        }
    }

    public func recentFiles() async throws -> [RemoteFile] {
        let since = Date.now.addingTimeInterval(-30 * 86400)
        var folders = try await existing(["DCIM", "Pictures", "Movies", "Download", "Recordings"].map { Self.home + "/" + $0 }), found: [RemoteFile] = []
        // One folder per request, so that opening a folder can go in between.
        while let dir = folders.popLast() {
            for f in (try? await list(dir)) ?? [] where !f.name.hasPrefix(".") {
                if f.isDirectory { if f.path.split(separator: "/").count < 7 { folders.append(f.path) } }
                else if f.modified > since { found.append(f) }
            }
            try Task.checkCancellation()
        }
        return Array(found.sorted { $0.modified > $1.modified }.prefix(12))
    }

    // MARK: Pictures

    /// The phone looks up its own pictures.
    public func mediaIDs(directory: String) async throws -> [String: Int] { [:] }

    public func thumbnail(_ file: RemoteFile, maxPixel: Int, mediaID: @Sendable () async -> Int?) async throws -> Thumbnail? {
        guard file.kind == .image || file.kind == .video else { return nil }
        let made = try await ask { s in
            try Self.fresh(s) {
                guard let h = try Self.locate(s, file.path).handle else { throw MTPError.badHandle }
                do { return try s.thumbnail(h) } catch MTPError.refused(let code) where MTPError.refused(code) != .badHandle { return Data() }
            }
        }
        if let t = ADB.decode(made, maxPixel: maxPixel) { return t }
        guard file.kind == .image, file.size <= 40_000_000 else { return nil }
        var data = Data()
        try await read(file.path, size: file.size) { data.append($0) }
        return ADB.decode(data, maxPixel: maxPixel)
    }

    // MARK: Phone to Mac

    /// Hands over a file piece by piece.
    private func read(_ path: String, size: Int64, _ take: (Data) throws -> Void) async throws {
        let (handle, id) = try await ask { s in
            try Self.fresh(s) {
                guard let h = try Self.locate(s, path).handle else { throw MTPError.badHandle }
                // Known from before, so make sure it is still there and still this file.
                guard try s.object(h).name == (path as NSString).lastPathComponent else { throw MTPError.badHandle }
                return (h, s.id)
            }
        }
        var done: Int64 = 0
        while done < size {
            let offset = UInt64(done), count = UInt32(min(Int64(Self.piece), size - done))
            let data = try await ask(in: id) { try $0.read(handle, from: offset, count: count) }
            guard !data.isEmpty, data.count <= Int(count) else { throw ADBError.failed("“\((path as NSString).lastPathComponent)” changed on the phone while it was being copied.") }
            try take(data)
            done += Int64(data.count)
        }
    }

    public func pull(_ remote: String, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(ADB.tempPrefix + UUID().uuidString + ".part")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let item = staging.appendingPathComponent("item")
        // Read again rather than trusting the list on screen, so a file that has grown is copied whole.
        let top = try await ask { s in
            try Self.fresh(s) {
                guard let h = try Self.locate(s, remote).handle else { throw ADBError.failed("Choose the files or folders to copy, not the whole storage.") }
                let o = try s.object(h)
                guard o.name == (remote as NSString).lastPathComponent else { throw MTPError.badHandle }
                return RemoteFile(path: remote, isDirectory: o.isFolder, size: Int64(clamping: o.size), modified: o.modified)
            }
        }

        var all = [(top, item)], next = 0
        while next < all.count {
            let (f, url) = all[next]
            next += 1
            guard f.isDirectory else { continue }
            for child in try await list(f.path) { all.append((child, url.appendingPathComponent(child.name))) }
        }
        let total = all.reduce(Int64(0)) { $0 + ($1.0.isDirectory ? 0 : $1.0.size) }
        var done: Int64 = 0
        for (f, url) in all {
            if f.isDirectory { try fm.createDirectory(at: url, withIntermediateDirectories: false); continue }
            try Data().write(to: url, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try await read(f.path, size: f.size) { data in
                try handle.write(contentsOf: data)
                done += Int64(data.count)
                if total > 0 { progress(Double(done) / Double(total)) }
            }
        }
        // Folders last, because adding a file changes the folder's date.
        for (f, url) in all.reversed() where f.modified != .distantPast { try? fm.setAttributes([.modificationDate: f.modified], ofItemAtPath: url.path) }
        try Task.checkCancellation()
        guard !fm.fileExists(atPath: destination.path) else { throw ADBError.alreadyExists(destination.lastPathComponent) }
        try fm.moveItem(at: item, to: destination)
    }

    // MARK: Changing files on the phone

    /// Looks at the phone afresh first, so a change never lands on a file that has since moved.
    /// Unlike reading, this never tries twice: the first try may have worked without saying so.
    private func change<T: Sendable>(_ work: @escaping @Sendable (MTPSession) throws -> T) async throws -> T {
        let id = try await ask { s in _ = try s.storages(); return s.id }
        return try await ask(in: id) { s in
            s.known = [:]
            // What was found on the way may not be true any more either.
            defer { s.known = [:] }
            return try work(s)
        }
    }

    /// Everything in a folder, by lowercased name, because shared storage ignores case.
    private static func names(_ s: MTPSession, in dir: String) throws -> [String: (file: RemoteFile, handle: UInt32)] {
        Dictionary(try list(s, dir).map { ($0.file.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
    }

    private static func check(_ name: String) throws {
        guard Parse.isValidName(name), name.utf16.count <= 254 else { throw ADBError.invalidName(name) }
    }

    public func makeDirectory(in dir: String, name: String) async throws {
        try Self.check(name)
        try await change { s in
            let place = try Self.locate(s, dir)
            guard try Self.names(s, in: dir)[name.lowercased()] == nil else { throw ADBError.alreadyExists(name) }
            _ = try s.create(name, isFolder: true, in: place.handle, storage: place.storage)
        }
    }

    public func rename(_ file: RemoteFile, to name: String) async throws {
        try Self.check(name)
        guard name != file.name else { return }
        let dir = (file.path as NSString).deletingLastPathComponent
        try await change { s in
            let all = try Self.names(s, in: dir)
            guard let mine = all[file.name.lowercased()], mine.file.name == file.name else { throw MTPError.badHandle }
            if name.lowercased() == file.name.lowercased() {
                try s.rename(mine.handle, to: ADB.tempPrefix + UUID().uuidString)
                do { try s.rename(mine.handle, to: name) } catch { try? s.rename(mine.handle, to: file.name); throw error }
                return
            }
            guard all[name.lowercased()] == nil else { throw ADBError.alreadyExists(name) }
            try s.rename(mine.handle, to: name)
        }
    }

    public func move(_ files: [RemoteFile], to dir: String) async throws {
        let files = try files.filter { try $0.needsMove(to: dir) }
        for (from, group) in Dictionary(grouping: files, by: { ($0.path as NSString).deletingLastPathComponent }) {
            try await change { s in
                guard s.canMove else { throw ADBError.failed("This phone can’t move files in File transfer mode. Turn on USB debugging to move them.") }
                let all = try Self.names(s, in: from), source = try Self.locate(s, from).storage, place = try Self.locate(s, dir)
                var taken = Set(try Self.names(s, in: dir).keys)
                for f in group {
                    guard let mine = all[f.name.lowercased()], mine.file.name == f.name else { throw MTPError.badHandle }
                    guard taken.insert(f.name.lowercased()).inserted else { throw ADBError.alreadyExists(f.name) }
                    try s.move(mine.handle, to: place.handle, storage: place.storage, isFar: place.storage != source)
                }
            }
        }
    }

    public func delete(_ files: [RemoteFile]) async throws {
        for f in files { guard f.path.hasPrefix("/"), Parse.isValidName(f.name) else { throw ADBError.invalidName(f.name) } }
        for (dir, group) in Dictionary(grouping: files, by: { ($0.path as NSString).deletingLastPathComponent }) {
            try await change { s in
                let all = try Self.names(s, in: dir)
                for f in group {
                    // Already gone is as good as deleted.
                    guard let hit = all[f.name.lowercased()], hit.file.name == f.name else { continue }
                    try s.delete(hit.handle)
                }
            }
        }
    }

    // MARK: Mac to phone

    private struct Item { let url: URL, name: String, isFolder: Bool, size: Int, modified: Date?, parent: Int? }

    /// Everything to send, folders before what is in them.
    private static func items(_ local: URL, name: String) throws -> [Item] {
        var all: [Item] = []
        func add(_ url: URL, _ name: String, _ parent: Int?, inside: Set<String>) throws {
            try check(name)
            let real = url.resolvingSymlinksInPath()
            let a = try FileManager.default.attributesOfItem(atPath: real.path), type = a[.type] as? FileAttributeType
            let date = a[.modificationDate] as? Date
            if type == .typeDirectory {
                guard !inside.contains(real.path) else { throw ADBError.failed("“\(name)” contains a link back to itself, so it can’t be sent.") }
                let me = all.count
                all.append(Item(url: real, name: name, isFolder: true, size: 0, modified: date, parent: parent))
                for child in try FileManager.default.contentsOfDirectory(atPath: real.path).sorted() {
                    try add(real.appendingPathComponent(child), child, me, inside: inside.union([real.path]))
                }
            } else if type == .typeRegular {
                all.append(Item(url: real, name: name, isFolder: false, size: (a[.size] as? NSNumber)?.intValue ?? 0, modified: date, parent: parent))
            }
        }
        try add(local, name, nil, inside: [])
        guard !all.isEmpty else { throw ADBError.failed("“\(name)” isn’t a file or a folder.") }
        return all
    }

    /// Sent in one go up to this size, which keeps the file's date. Bigger ones go in pieces, so that
    /// they can be cancelled and folders can still be opened meanwhile, and get the date they were sent.
    static let wholeLimit = 32 << 20

    public func push(_ local: URL, toDirectory dir: String, name: String, replace: Bool, id: UUID,
                     progress: @escaping @Sendable (Double) -> Void) async throws {
        try Self.check(name)
        let partial = ADB.partialPath(in: dir, id: id)
        let items = try Self.items(local, name: (partial as NSString).lastPathComponent)
        let total = items.reduce(0) { $0 + $1.size }
        do {
            let (place, session, inPieces) = try await change { s in
                let place = try Self.locate(s, dir)
                if let free = try s.storages().first(where: { $0.id == place.storage })?.free, free < UInt64(total) {
                    throw ADBError.failed("There isn’t enough space on the phone. This needs \(Int64(total).formatted(.byteCount(style: .file))), and \(Int64(clamping: free).formatted(.byteCount(style: .file))) is free.")
                }
                return (place, s.id, s.writesInPieces)
            }
            var handles: [UInt32] = [], done = 0
            for item in items {
                try Task.checkCancellation()
                let parent = item.parent.map { handles[$0] } ?? place.handle, before = done
                if item.isFolder {
                    handles.append(try await ask(in: session) { try $0.create(item.name, isFolder: true, in: parent, storage: place.storage) })
                    continue
                }
                let file = try FileHandle(forReadingFrom: item.url)
                defer { try? file.close() }
                if item.size <= Self.wholeLimit || !inPieces {
                    guard item.size < Int(UInt32.max) - 12 else { throw ADBError.failed("This phone can’t receive files over 4 GB without USB debugging.") }
                    handles.append(try await ask(in: session) { s in
                        let h = try s.create(item.name, isFolder: false, size: item.size, modified: item.modified, in: parent, storage: place.storage)
                        var sent = 0
                        try s.fill(length: item.size) {
                            let data = try file.read(upToCount: min(1 << 20, item.size - sent)) ?? Data()
                            sent += data.count
                            if total > 0 { progress(Double(before + sent) / Double(total)) }
                            return data
                        }
                        return h
                    })
                } else {
                    let h = try await ask(in: session) { s in
                        let h = try s.create(item.name, isFolder: false, in: parent, storage: place.storage)
                        try s.fill(length: 0) { Data() }
                        try s.beginEdit(h)
                        return h
                    }
                    handles.append(h)
                    var sent = 0
                    while sent < item.size {
                        let data = try file.read(upToCount: min(Int(Self.piece), item.size - sent)) ?? Data(), at = UInt64(sent)
                        guard !data.isEmpty else { throw ADBError.failed("“\(item.url.lastPathComponent)” changed while it was being sent.") }
                        try await ask(in: session) { try $0.write(data, to: h, at: at) }
                        sent += data.count
                        progress(Double(before + sent) / Double(total))
                    }
                    try await ask(in: session) { try $0.endEdit(h) }
                }
                done += item.size
            }
            let top = handles[0]
            // One request to the link, so cancelling can't interrupt the swap halfway.
            try await change { s in
                guard s.id == session else { throw MTPError.broken("disconnected") }
                let old = try Self.names(s, in: dir)[name.lowercased()]
                guard let old else { return try s.rename(top, to: name) }
                guard replace else { throw ADBError.alreadyExists(name) }
                try s.rename(old.handle, to: ADB.tempPrefix + id.uuidString + ".old")
                do { try s.rename(top, to: name) } catch { try? s.rename(old.handle, to: old.file.name); throw error }
                try s.delete(old.handle)
            }
        } catch {
            // Detached, because this has to happen after cancelling too.
            await Task.detached { try? await self.delete([RemoteFile(path: partial, isDirectory: false, size: 0, modified: .now)]) }.value
            throw error
        }
    }

    public func recover(_ uploads: [UnfinishedUpload]) async throws {
        for u in uploads where ADB.isPartial(u.partial) {
            let dir = (u.partial as NSString).deletingLastPathComponent
            let part = (u.partial as NSString).lastPathComponent, final = (u.final as NSString).lastPathComponent
            try await change { s in
                let all: [String: (file: RemoteFile, handle: UInt32)]
                do { all = try Self.names(s, in: dir) } catch MTPError.refused(MTPCode.badHandle) { return }
                if let old = all[(part.dropLast(".part".count) + ".old").lowercased()] {
                    if all[final.lowercased()] != nil { try s.delete(old.handle) } else { try s.rename(old.handle, to: final) }
                }
                if let p = all[part.lowercased()] { try s.delete(p.handle) }
            }
        }
    }
}
