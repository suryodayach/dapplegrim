import Foundation

/// The files on one phone, however the Mac is connected to it.
public protocol PhoneFiles: Sendable {
    func list(_ dir: String) async throws -> [RemoteFile]
    func makeDirectory(in dir: String, name: String) async throws
    func rename(_ file: RemoteFile, to name: String) async throws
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

/// What only works with USB debugging on.
public protocol PhoneTools: Sendable {
    /// A PNG of what the phone's screen shows now.
    func screenshot() async throws -> Data
    func install(apk: URL) async throws
}
