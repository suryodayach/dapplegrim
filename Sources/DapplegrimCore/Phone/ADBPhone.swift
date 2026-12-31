import Foundation

/// One phone reached through adb.
public struct ADBPhone: PhoneFiles, PhoneTools {
    let adb: ADB
    let serial: String
    public init(adb: ADB, serial: String) { self.adb = adb; self.serial = serial }

    public func list(_ dir: String) async throws -> [RemoteFile] { try await adb.list(serial, dir) }
    public func makeDirectory(in dir: String, name: String) async throws { try await adb.makeDirectory(serial, in: dir, name: name) }
    public func rename(_ file: RemoteFile, to name: String) async throws { try await adb.rename(serial, file, to: name) }
    public func move(_ files: [RemoteFile], to dir: String) async throws { try await adb.move(serial, files, to: dir) }
    public func delete(_ files: [RemoteFile]) async throws { try await adb.delete(serial, files) }

    public func push(_ local: URL, toDirectory dir: String, name: String, replace: Bool, id: UUID,
                     progress: @escaping @Sendable (Double) -> Void) async throws {
        try await adb.push(serial, local: local, toDirectory: dir, name: name, replace: replace, id: id, progress: progress)
    }
    public func pull(_ remote: String, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await adb.pull(serial, remote: remote, to: destination, replace: false, progress: progress)
    }
    public func recover(_ uploads: [UnfinishedUpload]) async throws { try await adb.recover(serial, uploads) }

    public func existing(_ dirs: [String]) async throws -> [String] { try await adb.existing(serial, dirs) }
    public func removableVolumes() async throws -> [String] { try await adb.removableVolumes(serial) }
    public func space() async throws -> StorageSpace? { try await adb.space(serial) }
    public func recentFiles() async throws -> [RemoteFile] { try await adb.recentFiles(serial) }

    public func mediaIDs(directory: String) async throws -> [String: Int] { try await adb.mediaIDs(serial, directory: directory) }
    public func thumbnail(_ file: RemoteFile, maxPixel: Int, mediaID: @Sendable () async -> Int?) async throws -> Thumbnail? {
        try await adb.thumbnail(serial, file, maxPixel: maxPixel, mediaID: mediaID)
    }

    public func screenshot() async throws -> Data { try await adb.screenshot(serial) }
    public func install(apk: URL) async throws { try await adb.install(serial, apk: apk) }

    public func apps() async throws -> [PhoneApp] { try await adb.apps(serial) }
    public func apkFiles(_ package: String) async throws -> [RemoteFile] { try await adb.apkFiles(serial, package: package) }
    public func open(_ package: String) async throws { try await adb.open(serial, package: package) }
    public func stop(_ package: String) async throws { try await adb.stop(serial, package: package) }
    public func clearData(_ package: String) async throws { try await adb.clearData(serial, package: package) }
    public func uninstall(_ package: String) async throws { try await adb.uninstall(serial, package: package) }
    public func logs(_ package: String) async throws -> String { try await adb.logs(serial, package: package) }
    public func lastCrash(_ package: String) async throws -> String? { try await adb.lastCrash(serial, package: package) }
    public func mirror(helper: URL) async throws -> MirrorLink { try await adb.mirror(serial, helper: helper) }
}
