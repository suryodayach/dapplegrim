@testable import DapplegrimCore
import XCTest
@testable import Dapplegrim

/// The app with a phone that isn't reached through adb: a folder on the Mac stands in for it.
@MainActor
final class PhoneWithoutDebuggingTests: XCTestCase {
    private var folder: URL!, model: AppModel!, defaults: UserDefaults!, suite = ""

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("dapplegrim-standin-" + UUID().uuidString)
        for d in ["phone/sdcard/Download", "mac"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        suite = "dapplegrim-standin-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        model = AppModel(defaults: defaults)
        let phone = FolderPhone(root: folder.appendingPathComponent("phone"))
        model.devices.standIn = { Connection(serial: $0, files: phone, tools: nil) }
        model.devices.apply([Device(serial: "S", state: .ready, model: "edge")], [])
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }
    private func onPhone(_ path: String) -> URL { folder.appendingPathComponent("phone" + path) }

    func testDoneWithASelectionUntilItIsClickedAgain() async throws {
        for n in ["a.txt", "b.txt", "c.txt"] { try Data(n.utf8).write(to: onPhone("/sdcard/Download/" + n)) }
        let b = model.browser
        b.go("/sdcard/Download")
        try await wait("files") { b.visibleCount == 3 }
        b.selection = ["/sdcard/Download/a.txt", "/sdcard/Download/b.txt"]
        model.spend([b.selected[0]]); XCTAssertFalse(b.isSpent, "that was another file")
        model.spend(b.selected); XCTAssertTrue(b.isSpent)
        b.reload()
        try FileManager.default.removeItem(at: onPhone("/sdcard/Download/b.txt"))
        try await wait("reload") { b.selection.count == 1 }
        XCTAssertTrue(b.isSpent, "a refresh is not a click")
        b.selection = ["/sdcard/Download/c.txt"]; XCTAssertFalse(b.isSpent)
    }

    func testDoubleClickLeavesAppsAndUnknownFilesAlone() {
        for name in ["big.apk", "all.zip", "data.bin", "noextension"] {
            let f = RemoteFile(path: "/sdcard/Download/" + name, isDirectory: false, size: 1, modified: .now)
            model.openFromClick(f)
            XCTAssertEqual(model.unopened, f); XCTAssertTrue(model.transfers.all.isEmpty, name)
        }
        model.openFromClick(RemoteFile(path: "/sdcard/Download", isDirectory: true, size: 0, modified: .now))
        XCTAssertNil(model.unopened); XCTAssertEqual(model.browser.path, "/sdcard/Download")
    }

    func testCopiesCanBeTakenBackUnlessTheyReplacedSomething() async throws {
        let a = folder.appendingPathComponent("mac/new.txt")
        try Data("new".utf8).write(to: a)
        model.upload([a], to: "/sdcard/Download")
        try await wait("upload") { self.model.transfers.all.first?.state == .done }
        let t = model.transfers.all[0]
        guard case .phone(let serial, let file)? = t.copy else { return XCTFail("nothing to take back") }
        XCTAssertEqual(file.path, "/sdcard/Download/new.txt")
        model.remove([], [serial: [file]], of: t.trip)
        try await wait("removal") { !FileManager.default.fileExists(atPath: self.onPhone("/sdcard/Download/new.txt").path) }
        XCTAssertTrue(model.transfers.all.isEmpty); XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
    }

    func testBrowseSendAndSave() async throws {
        XCTAssertNil(model.devices.adb)
        try await wait("shortcuts") { self.model.shortcuts == [AppModel.downloads] }
        let file = folder.appendingPathComponent("mac/a.txt")
        try Data("hello".utf8).write(to: file)
        model.browser.go(AppModel.downloads)
        model.upload([file], to: AppModel.downloads)
        try await wait("upload") { self.model.browser.sections.flatMap(\.files).map(\.name) == ["a.txt"] }
        XCTAssertEqual(try Data(contentsOf: onPhone("/sdcard/Download/a.txt")), Data("hello".utf8))

        let item = try XCTUnwrap(model.browser.item(model.browser.sections[0].files[0]))
        let back = folder.appendingPathComponent("mac/back.txt")
        model.download(item, to: back)
        try await wait("download") { self.model.transfers.activeCount == 0 }
        XCTAssertEqual(try Data(contentsOf: back), Data("hello".utf8))
    }

    /// Installing needs USB debugging, so an app is copied without asking. A question would hang this test.
    func testAppIsCopiedWithoutAsking() async throws {
        let apk = folder.appendingPathComponent("mac/game.apk")
        try Data("apk".utf8).write(to: apk)
        model.quickSend([apk])
        try await wait("copy") { FileManager.default.fileExists(atPath: self.onPhone("/sdcard/Download/game.apk").path) }
        try await wait("transfer") { self.model.transfers.activeCount == 0 }
        XCTAssertFalse(model.transfers.all.contains { $0.kind == .install })
    }

    func testFilesAppearOnceUnlocked() async throws {
        let lock = Lock(), phone = FolderPhone(root: folder.appendingPathComponent("phone"), lock: lock)
        lock.isLocked = true
        model.unlockPause = .milliseconds(20)
        model.devices.standIn = { Connection(serial: $0, files: phone, tools: nil) }
        model.devices.apply([], []); model.devices.apply([Device(serial: "L", state: .ready, model: "edge")], [])
        try await wait("message") { self.model.browser.loadError == "Unlock the phone to see its files." }
        lock.isLocked = false
        try await wait("files") { self.model.browser.loadError == nil && self.model.browser.sections.flatMap(\.files).map(\.name) == ["Download"] && self.model.shortcuts == [AppModel.downloads] }
    }

    func testNoScreenshot() async throws {
        model.takeScreenshot(in: folder, reveal: false)
        XCTAssertTrue(model.transfers.all.isEmpty)
    }
}

private final class Lock: @unchecked Sendable { var isLocked = false }

private struct FolderPhone: PhoneFiles {
    let root: URL
    var lock = Lock()
    private func check() throws { if lock.isLocked { throw ADBError.locked } }
    private func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    func list(_ dir: String) async throws -> [RemoteFile] {
        try check()
        return try FileManager.default.contentsOfDirectory(atPath: url(dir).path).map { name in
            let path = Parse.join(dir, name), a = try FileManager.default.attributesOfItem(atPath: url(path).path)
            return RemoteFile(path: path, isDirectory: a[.type] as? FileAttributeType == .typeDirectory,
                              size: (a[.size] as? NSNumber)?.int64Value ?? 0, modified: a[.modificationDate] as? Date ?? .distantPast)
        }
    }
    func makeDirectory(in dir: String, name: String) async throws {
        try FileManager.default.createDirectory(at: url(Parse.join(dir, name)), withIntermediateDirectories: false)
    }
    func rename(_ file: RemoteFile, to name: String) async throws {
        try FileManager.default.moveItem(at: url(file.path), to: url(file.path).deletingLastPathComponent().appendingPathComponent(name))
    }
    func delete(_ files: [RemoteFile]) async throws { for f in files { try FileManager.default.removeItem(at: url(f.path)) } }
    func push(_ local: URL, toDirectory dir: String, name: String, replace: Bool, id: UUID, progress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.copyItem(at: local, to: url(Parse.join(dir, name)))
    }
    func pull(_ remote: String, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.copyItem(at: url(remote), to: destination)
    }
    func recover(_ uploads: [UnfinishedUpload]) async throws {}
    func existing(_ dirs: [String]) async throws -> [String] { try check(); return dirs.filter { FileManager.default.fileExists(atPath: url($0).path) } }
    func removableVolumes() async throws -> [String] { try check(); return [] }
    func recentFiles() async throws -> [RemoteFile] { [] }
    func mediaIDs(directory: String) async throws -> [String: Int] { [:] }
    func thumbnail(_ file: RemoteFile, maxPixel: Int, mediaID: @Sendable () async -> Int?) async throws -> Thumbnail? { nil }
}
