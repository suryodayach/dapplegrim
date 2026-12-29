import Foundation

extension ADB {
    /// A name with a line break would be read as a different file, so leave those out.
    static let skipLineBreaks = "! -name '*\n*'"

    public func list(_ serial: String, _ dir: String, scope: Scope = .shared) async throws -> [RemoteFile] {
        // The trailing slash follows /sdcard, which is a symlink.
        let root = Parse.quote(dir.hasSuffix("/") ? dir : dir + "/")
        let r = try await shell(serial, scope, "find \(root) -mindepth 1 -maxdepth 1 \(Self.skipLineBreaks) -exec stat -L -c '%f %s %Y %n' {} +; echo \"\(Parse.endMarker)$?\"")
        guard let (files, status) = Parse.listing(r.stdout) else { throw r.status == 0 ? .failed("The phone stopped responding.") : Self.error(r) }
        // Unreadable children make find fail while the rest is still good.
        if files.isEmpty && status != 0 { throw Self.error(r) }
        return files.filter { !$0.name.hasPrefix(Self.tempPrefix) }
    }

    public func space(_ serial: String) async throws -> StorageSpace? {
        Parse.space(try await shell(serial, .shared, "df -k /sdcard/").stdout)
    }

    public func makeDirectory(_ serial: String, in dir: String, name: String, scope: Scope = .shared) async throws {
        guard Parse.isValidName(name) else { throw ADBError.invalidName(name) }
        let path = Parse.quote(Parse.join(dir, name))
        try await commit(serial, scope, "[ -e \(path) ] && exit 17; mkdir \(path)", name: name)
    }

    public func delete(_ serial: String, _ files: [RemoteFile], scope: Scope = .shared) async throws {
        for f in files {
            guard f.path.hasPrefix("/"), Parse.isValidName(f.name) else { throw ADBError.invalidName(f.name) }
            try await commit(serial, scope, "rm -rf \(Parse.quote(f.path))", name: f.name)
        }
    }

    public func rename(_ serial: String, _ file: RemoteFile, to name: String, scope: Scope = .shared) async throws {
        guard Parse.isValidName(name) else { throw ADBError.invalidName(name) }
        guard name != file.name else { return }
        let dir = (file.path as NSString).deletingLastPathComponent
        let from = Parse.quote(file.path), to = Parse.quote(Parse.join(dir, name))
        if scope == .shared, name.lowercased() == file.name.lowercased() {
            // Shared storage ignores case, so a case-only rename goes through a temporary name.
            let tmp = Parse.quote(Parse.join(dir, Self.tempPrefix + UUID().uuidString))
            try await commit(serial, scope, "mv \(from) \(tmp) && if [ -e \(to) ]; then mv \(tmp) \(from); exit 17; fi && { mv \(tmp) \(to) || { mv \(tmp) \(from); exit 1; }; }", name: name)
            return
        }
        try await commit(serial, scope, "[ -e \(to) ] && exit 17; mv \(from) \(to)", name: name)
    }

    /// One at a time, so the files before one that fails stay moved.
    public func move(_ serial: String, _ files: [RemoteFile], to dir: String, scope: Scope = .shared) async throws {
        // All are checked first, so a folder that can't go there stops everything before it starts.
        for f in try files.filter({ try $0.needsMove(to: dir, ignoringCase: scope == .shared) }) {
            try Task.checkCancellation()
            // The phone itself looks for the name, so it ignores case wherever the storage does. -L finds a link that leads nowhere.
            let from = Parse.quote(f.path), to = Parse.quote(Parse.join(dir, f.name)), taken = "{ [ -e \(to) ] || [ -L \(to) ]; } && exit 17"
            if Self.storage(f.path) != Self.storage(dir) { try await moveFar(serial, f, to: dir, scope: scope); continue }
            // Detached, so cancelling can't interrupt it halfway.
            try await Task.detached { try await commit(serial, scope, "\(taken); mv \(from) \(to)", name: f.name) }.value
        }
    }

    /// The internal storage, or the SD card or USB drive a path is on.
    static func storage(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count >= 2 && parts[0] == "storage" && parts[1].wholeMatch(of: #/[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}/#) != nil ? String(parts[1]) : ""
    }

    /// To or from an SD card, moving means copying everything and then removing the original, which can take
    /// an hour for a big camera folder. The copy is made under a temporary name, as uploads are, so a phone
    /// unplugged halfway never leaves half a file under the real one, and the original goes only once the copy is whole.
    func moveFar(_ serial: String, _ f: RemoteFile, to dir: String, scope: Scope = .shared) async throws {
        let from = Parse.quote(f.path), to = Parse.quote(Parse.join(dir, f.name)), tmp = Parse.quote(Parse.join(dir, Self.tempPrefix + UUID().uuidString + ".moving"))
        let script = """
        { [ -e \(to) ] || [ -L \(to) ]; } && exit 17
        rm -rf \(Parse.quote(dir))/\(Self.tempPrefix)*.moving
        cp -a \(from) \(tmp) && mv \(tmp) \(to) && rm -rf \(from); s=$?
        [ $s = 0 ] || rm -rf \(tmp); exit $s
        """
        // Detached, so cancelling can't interrupt it halfway. It has all day.
        try await Task.detached { try await commit(serial, scope, script, name: f.name, timeout: 86_400) }.value
    }
}
