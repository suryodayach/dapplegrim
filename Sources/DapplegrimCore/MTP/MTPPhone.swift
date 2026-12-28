import Foundation

/// One phone reached through its File transfer mode, without USB debugging.
/// Folders have the same paths as with adb, so the rest of the app can't tell the difference.
public final class MTPPhone: PhoneFiles {
    static let home = "/sdcard"
    /// Small enough that opening a folder never waits long behind a big copy.
    static let piece: UInt32 = 4 << 20
    private let link: MTPLink

    public convenience init(serial: String) { self.init(MTPLink { try MTPUSB(serial: serial) }) }
    init(_ link: MTPLink) { self.link = link }

    /// Lets go of the phone, so other apps can use it.
    public func close() async { await link.close() }

    private func ask<T: Sendable>(in id: UUID? = nil, _ work: @escaping @Sendable (MTPSession) throws -> T) async throws -> T {
        do { return try await link.run(in: id, work) } catch let error as MTPError {
            switch error {
            case .badHandle: throw ADBError.failed("That file or folder is no longer on the phone.")
            case .refused: throw ADBError.failed("The phone refused. Unlock it and try again.")
            case .broken: throw ADBError.failed("The phone stopped responding. Unlock it, and check that its USB mode is still File transfer.")
            }
        }
    }

    // MARK: Finding files

    /// The top folder of each storage. Internal storage comes first.
    private static func roots(_ s: MTPSession) throws -> [(path: String, storage: UInt32)] {
        let all = try s.storages()
        guard !all.isEmpty else { throw ADBError.failed("The phone isn’t sharing its files. Unlock it, then refresh.") }
        // Android always gives internal storage this number.
        let main = all.first { $0.id == 0x0001_0001 } ?? all[0]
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

    private static let readOnly = ADBError.failed("Changing files on the phone needs USB debugging for now.")
    public func makeDirectory(in dir: String, name: String) async throws { throw Self.readOnly }
    public func rename(_ file: RemoteFile, to name: String) async throws { throw Self.readOnly }
    public func delete(_ files: [RemoteFile]) async throws { throw Self.readOnly }
    public func push(_ local: URL, toDirectory dir: String, name: String, replace: Bool, id: UUID,
                     progress: @escaping @Sendable (Double) -> Void) async throws { throw Self.readOnly }
    /// Fails rather than doing nothing, so the clean-up is still remembered for next time.
    public func recover(_ uploads: [UnfinishedUpload]) async throws { throw Self.readOnly }
}
