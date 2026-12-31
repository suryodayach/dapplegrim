import Foundation

/// The files on one phone, however the Mac is connected to it.
public protocol PhoneFiles: Sendable {
    func list(_ dir: String) async throws -> [RemoteFile]
    func makeDirectory(in dir: String, name: String) async throws
    func rename(_ file: RemoteFile, to name: String) async throws
    /// Moves files or folders into another folder on the phone. Nothing already there is replaced.
    func move(_ files: [RemoteFile], to dir: String) async throws
    func delete(_ files: [RemoteFile]) async throws

    /// Copies a file or folder to the phone. It gets its real name only once it is complete.
    func push(_ local: URL, toDirectory dir: String, name: String, replace: Bool, id: UUID,
              progress: @escaping @Sendable (Double) -> Void) async throws
    /// Copies a file or folder to the Mac. Never replaces what is already there.
    func pull(_ remote: String, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws
    /// Tidies up after uploads that were cut off.
    func recover(_ uploads: [UnfinishedUpload]) async throws

    /// Returns the given folders that exist, in the same order.
    func existing(_ dirs: [String]) async throws -> [String]
    /// SD cards and USB drives.
    func removableVolumes() async throws -> [String]
    func recentFiles() async throws -> [RemoteFile]
    /// Room on the internal storage, or nil when the phone doesn’t say.
    func space() async throws -> StorageSpace?

    /// Maps file names in a folder to the ids Android's media library gave them.
    func mediaIDs(directory: String) async throws -> [String: Int]
    func thumbnail(_ file: RemoteFile, maxPixel: Int, mediaID: @Sendable () async -> Int?) async throws -> Thumbnail?
}

extension PhoneFiles { public func space() async throws -> StorageSpace? { nil } }

extension RemoteFile {
    /// False when the file is in that folder already. Fails for a folder that would end up inside itself.
    /// Compares bytes, as `Parse` does, because two names that look the same can be different files.
    func needsMove(to dir: String, ignoringCase: Bool = true) throws -> Bool {
        guard path.hasPrefix("/"), Parse.isValidName(name) else { throw ADBError.invalidName(name) }
        guard dir.hasPrefix("/") else { throw ADBError.invalidName(dir) }
        func bytes(_ s: String) -> [UInt8] { Array((ignoringCase ? s.lowercased() : s).utf8) }
        let target = bytes(Parse.join(dir, ""))
        guard !target.starts(with: bytes(path + "/")) else { throw ADBError.failed("“\(name)” can’t be moved into itself.") }
        return bytes(Parse.join((path as NSString).deletingLastPathComponent, "")) != target
    }
}

/// What only works with USB debugging on.
public protocol PhoneTools: Sendable {
    /// A PNG of what the phone's screen shows now.
    func screenshot() async throws -> Data
    func install(apk: URL) async throws

    /// The apps someone installed, without the ones the phone came with.
    func apps() async throws -> [PhoneApp]
    /// The files an app is made of: one APK, or several for an app that came in parts.
    func apkFiles(_ package: String) async throws -> [RemoteFile]
    /// Brings the app to the front on the phone.
    func open(_ package: String) async throws
    func stop(_ package: String) async throws
    /// Removes everything the app stored. The app itself stays.
    func clearData(_ package: String) async throws
    func uninstall(_ package: String) async throws
    /// The newest lines the phone still holds from one app. Empty when it holds none.
    func logs(_ package: String) async throws -> String
    /// What the phone wrote down the last time the app crashed, or nil when it remembers no crash of it.
    func lastCrash(_ package: String) async throws -> String?

    /// Starts sending the phone's screen. `helper` is the program from `MirrorHelper` that does it on the phone.
    func mirror(helper: URL) async throws -> MirrorLink
}

extension PhoneTools {
    public func mirror(helper: URL) async throws -> MirrorLink { throw ADBError.failed("This phone’s screen can’t be mirrored.") }
}
