import AppKit
@testable import DapplegrimCore
import XCTest
@testable import Dapplegrim

/// What needs USB debugging, with a stand-in for the phone: screenshots and the Apps page.
@MainActor
final class PhoneToolsTests: XCTestCase {
    private var model: AppModel!, phone: FakePhone!, mac: URL!, board: NSPasteboard!, suite = ""

    override func setUp() async throws {
        suite = "dapplegrim-tools-" + UUID().uuidString
        mac = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
        model = AppModel(defaults: UserDefaults(suiteName: suite)!)
        board = NSPasteboard.withUniqueName()
        model.clipboard = board
        phone = FakePhone()
        let phone = phone!
        model.devices.standIn = { Connection(serial: $0, files: phone, tools: phone) }
        model.devices.apply([Device(serial: "S", state: .ready, model: "edge")], [])
    }

    override func tearDown() async throws {
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: mac)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }
    private var saved: [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: mac.path)) ?? []).sorted() }
    private var settled: Bool { model.transfers.all.allSatisfy { !$0.isActive } }

    func testScreenshotGoesToTheClipboardAndNowhereElse() async throws {
        model.takeScreenshot()
        try await wait("the screenshot") { self.model.transfers.all.map(\.state) == [.done] }
        XCTAssertEqual(board.data(forType: .png), FakePhone.png)
        XCTAssertNotNil(NSImage(pasteboard: board), "it pastes as a picture")
        XCTAssertNil(model.transfers.all[0].result, "no file was made")
        XCTAssertEqual(saved, [])

        // Whoever asked hears how it went: the mirror window says so beside its button.
        var heard: [String] = []
        model.takeScreenshot { heard.append($0 == nil ? "copied" : "failed") }
        try await wait("the first answer") { heard.count == 1 }
        phone.state.failure = "The phone didn’t send a screenshot."
        model.takeScreenshot { heard.append($0 == nil ? "copied" : "failed") }
        try await wait("both answers") { heard.count == 2 }
        XCTAssertEqual(heard, ["copied", "failed"])
        phone.state.failure = nil

        // Still a file for anyone who wants one, and the same one if they ask twice.
        model.saveScreenshot(in: mac, reveal: false)
        model.saveScreenshot(in: mac, reveal: false)
        XCTAssertEqual(saved.count, 1)
        XCTAssertTrue(saved[0].hasPrefix("Phone Screenshot ") && saved[0].hasSuffix(".png"), saved[0])
        XCTAssertEqual(try Data(contentsOf: mac.appendingPathComponent(saved[0])), FakePhone.png)
    }

    func testFailedScreenshotLeavesTheClipboardAlone() async throws {
        board.clearContents(); board.setString("kept", forType: .string)
        phone.state.failure = "The phone didn’t send a screenshot."
        model.takeScreenshot()
        try await wait("the failure") { self.model.transfers.all.map(\.state) == [.failed("The phone didn’t send a screenshot.")] }
        XCTAssertEqual(board.string(forType: .string), "kept")
        XCTAssertNil(model.screenshot)
        phone.state.failure = nil
        model.transfers.retry(model.transfers.all[0])
        try await wait("the retry") { self.model.transfers.all.map(\.state) == [.done] }
        XCTAssertEqual(board.data(forType: .png), FakePhone.png)
    }

    func testLogsAndTheLastCrashGoToTheClipboardAsText() async throws {
        let notes = PhoneApp(package: "com.example.notes")
        phone.state.logs = "12-31 10:00:00.000  1  1 I Notes: saved"
        model.copyLogs(notes)
        try await wait("the logs") { self.model.transfers.all.map(\.state) == [.done] }
        XCTAssertEqual(board.string(forType: .string), "12-31 10:00:00.000  1  1 I Notes: saved")
        XCTAssertEqual(model.transfers.all[0].name, "Logs from com.example.notes")
        XCTAssertEqual(saved, [], "no file was made")

        // Nothing to copy leaves what was on the clipboard, and says why.
        model.copyLastCrash(notes)
        try await wait("no crash") { self.model.transfers.all.last?.state == .failed("The phone remembers no crash of this app.") }
        phone.state.logs = ""
        model.copyLogs(notes)
        try await wait("no logs") { self.model.transfers.all.last?.state == .failed("The phone holds no logs from this app. Use the app, then try again.") }
        XCTAssertEqual(board.string(forType: .string), "12-31 10:00:00.000  1  1 I Notes: saved")

        // After the crash happens, Retry finds it.
        phone.state.crash = "FATAL EXCEPTION: main"
        model.transfers.retry(model.transfers.all[1])
        try await wait("the crash") { self.model.transfers.all[1].state == .done }
        XCTAssertEqual(board.string(forType: .string), "FATAL EXCEPTION: main")
        XCTAssertEqual(phone.state.did, ["logs com.example.notes", "crash com.example.notes", "logs com.example.notes", "crash com.example.notes"])
    }

    func testAppsAreListedFilteredAndSorted() async throws {
        XCTAssertTrue(model.apps.all.isEmpty, "nothing is asked of the phone until the page opens")
        model.apps.isShowing = true
        try await wait("the apps") { self.model.apps.all.count == 3 && !self.model.apps.isLoading }
        XCTAssertEqual(model.apps.visible.map(\.package), ["com.example.notes", "org.sample.game", "org.sample.old"])
        model.apps.sort = .updated
        XCTAssertEqual(model.apps.visible.map(\.package), ["org.sample.game", "org.sample.old", "com.example.notes"], "newest first, undated last")
        model.apps.filter = "SAMPLE"
        XCTAssertEqual(model.apps.visible.map(\.package), ["org.sample.game", "org.sample.old"])

        // Opening a folder leaves the page.
        model.show("/sdcard/Download")
        XCTAssertFalse(model.apps.isShowing); XCTAssertEqual(model.browser.path, "/sdcard/Download")
    }

    func testUninstallAndEraseReloadTheList() async throws {
        model.apps.isShowing = true
        try await wait("the apps") { self.model.apps.all.count == 3 }
        let c = try XCTUnwrap(model.devices.connection), game = model.apps.all[1]
        model.remove(game, on: c)
        XCTAssertEqual(model.apps.busy, [game.package])
        try await wait("the uninstall") { self.model.apps.all.count == 2 && self.model.apps.busy.isEmpty }
        // A second click on an app that is busy does nothing.
        model.erase(model.apps.all[0], on: c); model.openOnPhone(model.apps.all[1]); model.stop(model.apps.all[1])
        try await wait("the rest") { self.phone.state.did.count == 3 && self.model.apps.busy.isEmpty && !self.model.apps.isLoading }
        // The two that ran together may have started in either order.
        XCTAssertEqual(phone.state.did.sorted(), ["clear com.example.notes", "open org.sample.old", "uninstall org.sample.game"])
        model.stop(model.apps.all[1])
        try await wait("the stop") { self.phone.state.did.last == "stop org.sample.old" && self.model.apps.busy.isEmpty }
        XCTAssertNil(model.message)

        // What goes wrong is said, and the app is free again.
        phone.state.failure = "Failure [DELETE_FAILED_INTERNAL_ERROR]"
        model.remove(model.apps.all[0], on: c)
        try await wait("the failure") { self.model.message != nil }
        XCTAssertEqual(model.message, "Failure [DELETE_FAILED_INTERNAL_ERROR]")
    }

    func testSavingAnAPKAndAnAppInParts() async throws {
        model.apps.isShowing = true
        try await wait("the apps") { self.model.apps.all.count == 3 }
        model.saveAPK(model.apps.all[0], in: mac, reveal: false)
        try await wait("one file") { self.saved == ["com.example.notes.apk"] && self.settled }
        model.saveAPK(model.apps.all[0], in: mac, reveal: false)
        model.saveAPK(model.apps.all[1], in: mac, reveal: false)
        try await wait("the folder") { self.saved.count == 5 && self.settled }
        XCTAssertEqual(saved, ["com.example.notes 2.apk", "com.example.notes.apk", "org.sample.game", "org.sample.game/base.apk", "org.sample.game/split_config.en.apk"])
        XCTAssertEqual(try Data(contentsOf: mac.appendingPathComponent("org.sample.game/base.apk")), Data("/data/app/org.sample.game/base.apk".utf8))
        // The two asked for together may start in either order.
        XCTAssertEqual(model.transfers.all.map(\.name).sorted(), ["base.apk", "com.example.notes 2.apk", "com.example.notes.apk", "split_config.en.apk"])
    }

    /// Unplugging closes the way to a phone for good. Retry has to find the phone as it is now.
    func testRetryFindsThePhoneAgainAfterAReplug() async throws {
        let first = phone!, second = FakePhone()
        var plugged = first
        model.devices.standIn = { Connection(serial: $0, files: plugged, tools: plugged) }
        first.state.failure = "The phone stopped responding."
        let out = mac.appendingPathComponent("a.txt"), local = mac.appendingPathComponent("up.txt")
        try Data("up".utf8).write(to: local)
        model.download(RemoteItem(serial: "S", file: RemoteFile(path: "/sdcard/a.txt", isDirectory: false, size: 1, modified: .now)), to: out)
        model.upload([local], to: "/sdcard/Download")
        try await wait("both to fail") { self.model.transfers.all.count == 2 && self.model.transfers.all.allSatisfy { $0.state == .failed("The phone stopped responding.") } }
        plugged = second
        model.transfers.all.forEach(model.transfers.retry)
        try await wait("both to work") { self.model.transfers.all.map(\.state) == [.done, .done] }
        XCTAssertEqual(try Data(contentsOf: out), Data("/sdcard/a.txt".utf8))
        XCTAssertEqual(second.state.did, ["push up.txt"]); XCTAssertEqual(first.state.did, [])

        // What came off the phone is marked like a download, so macOS checks apps and installers before they open.
        XCTAssertNotNil(try out.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)

        // A phone that is gone says so, without trying.
        model.devices.apply([], [])
        model.download(RemoteItem(serial: "S", file: RemoteFile(path: "/sdcard/b.txt", isDirectory: false, size: 1, modified: .now)), to: mac.appendingPathComponent("b.txt"))
        try await wait("the answer") { self.model.transfers.all.last?.state == .failed("The phone isn’t connected. Plug it in and try again.") }
    }

    /// Listing the open folder after each of many files would hold up the copy.
    func testManyUploadsListTheFolderOnce() async throws {
        model.arrivalPause = .seconds(30)
        model.browser.go("/sdcard/Download")
        try await wait("the folder") { !self.model.browser.isLoading }
        let before = phone.state.lists["/sdcard/Download"] ?? 0
        let files = try (1...8).map { n in
            let url = mac.appendingPathComponent("\(n).txt"); try Data("x".utf8).write(to: url); return url
        }
        model.upload(files, to: "/sdcard/Download")
        try await wait("the uploads") { self.model.transfers.all.count == 8 && self.settled && !self.model.browser.isLoading }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(phone.state.did.count, 8)
        XCTAssertEqual((phone.state.lists["/sdcard/Download"] ?? 0) - before, 2, "once to look for names already taken, once at the end")
    }

    func testQuittingDoesNotWaitForAPhoneThatHangs() async throws {
        model.transfers.add(Transfer(name: "stuck", kind: .download, work: { _ in await Task.detached { try? await Task.sleep(for: .seconds(4)) }.value }))
        let start = Date()
        await model.shutDown(within: .milliseconds(200))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(model.transfers.all[0].state, .running, "it was still going, and the app quit anyway")
    }

    /// Where a click on the mirror window lands on the phone's picture, which is shown whole with room to spare beside it.
    func testClicksOnTheMirrorLandOnThePhonesPicture() {
        let window = CGRect(x: 0, y: 0, width: 600, height: 960), picture = CGSize(width: 864, height: 1920)
        // Half size, so 432 wide with 84 to spare on each side.
        XCTAssertEqual(MirrorDisplay.place(CGPoint(x: 84, y: 959.9), in: window, picture: picture), .init(x: 0, y: 0, width: 864, height: 1920))
        XCTAssertEqual(MirrorDisplay.place(CGPoint(x: 300, y: 480), in: window, picture: picture), .init(x: 432, y: 960, width: 864, height: 1920))
        XCTAssertNil(MirrorDisplay.place(CGPoint(x: 40, y: 480), in: window, picture: picture), "beside the picture")
        XCTAssertEqual(MirrorDisplay.place(CGPoint(x: 40, y: -30), in: window, picture: picture, held: true), .init(x: 0, y: 1919, width: 864, height: 1920), "a drag that ran off the edge stays on it")
        XCTAssertNil(MirrorDisplay.place(.zero, in: window, picture: .zero), "before the first picture")
    }

    /// A phone that can't be mirrored says so in the window, and the window can be closed again.
    func testMirroringThatCannotStartSaysWhy() async throws {
        model.mirror.start(phone, serial: "S", name: "edge", helper: mac.appendingPathComponent("none"))
        XCTAssertEqual(model.mirror.state, .starting)
        try await wait("the answer") { self.model.mirror.state == .failed("This phone’s screen can’t be mirrored.") }
        model.mirror.stop()
        XCTAssertEqual(model.mirror.state, .off); XCTAssertNil(model.mirror.serial)
    }

    func testAnotherPhoneClosesThePage() async throws {
        model.apps.isShowing = true
        try await wait("the apps") { self.model.apps.all.count == 3 }
        model.devices.apply([Device(serial: "T", state: .ready, model: "other")], [])
        XCTAssertFalse(model.apps.isShowing); XCTAssertTrue(model.apps.all.isEmpty)
    }
}

/// A phone with three apps and nothing in its folders.
private final class FakePhone: PhoneFiles, PhoneTools, @unchecked Sendable {
    struct State { var failure: String?; var did: [String] = []; var lists: [String: Int] = [:]; var apps = ["com.example.notes", "org.sample.game", "org.sample.old"]; var logs = "", crash: String? }
    private let lock = NSLock()
    private var held = State()
    var state: State { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }

    static let png: Data = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }()

    private func note(_ what: String) throws {
        try lock.withLock {
            if let failure = held.failure { throw ADBError.failed(failure) }
            held.did.append(what)
        }
    }

    func screenshot() async throws -> Data { try note("screenshot"); return Self.png }
    func install(apk: URL) async throws { try note("install " + apk.lastPathComponent) }
    func apps() async throws -> [PhoneApp] {
        state.apps.map { PhoneApp(package: $0, version: "1.0", updated: $0.hasSuffix("game") ? Date(timeIntervalSince1970: 2000) : $0.hasSuffix("old") ? Date(timeIntervalSince1970: 1000) : nil) }
    }
    func apkFiles(_ package: String) async throws -> [RemoteFile] {
        (package.hasSuffix("game") ? ["base.apk", "split_config.en.apk"] : ["base.apk"]).map { RemoteFile(path: "/data/app/\(package)/\($0)", isDirectory: false, size: 10, modified: .now) }
    }
    func open(_ package: String) async throws { try note("open " + package) }
    func stop(_ package: String) async throws { try note("stop " + package) }
    func clearData(_ package: String) async throws { try note("clear " + package) }
    func uninstall(_ package: String) async throws { try note("uninstall " + package); lock.withLock { held.apps.removeAll { $0 == package } } }

    func logs(_ package: String) async throws -> String { try note("logs " + package); return state.logs }
    func lastCrash(_ package: String) async throws -> String? { try note("crash " + package); return state.crash }

    func list(_ dir: String) async throws -> [RemoteFile] { lock.withLock { held.lists[dir, default: 0] += 1 }; return [] }
    func makeDirectory(in dir: String, name: String) async throws {}
    func rename(_ file: RemoteFile, to name: String) async throws {}
    func move(_ files: [RemoteFile], to dir: String) async throws {}
    func delete(_ files: [RemoteFile]) async throws {}
    func push(_ local: URL, toDirectory dir: String, name: String, replace: Bool, id: UUID, progress: @escaping @Sendable (Double) -> Void) async throws { try note("push " + name) }
    func pull(_ remote: String, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        if let failure = state.failure { throw ADBError.failed(failure) }
        try Data(remote.utf8).write(to: destination)
    }
    func recover(_ uploads: [UnfinishedUpload]) async throws {}
    func existing(_ dirs: [String]) async throws -> [String] { [] }
    func removableVolumes() async throws -> [String] { [] }
    func recentFiles() async throws -> [RemoteFile] { [] }
    func mediaIDs(directory: String) async throws -> [String: Int] { [:] }
    func thumbnail(_ file: RemoteFile, maxPixel: Int, mediaID: @Sendable () async -> Int?) async throws -> Thumbnail? { nil }
}
