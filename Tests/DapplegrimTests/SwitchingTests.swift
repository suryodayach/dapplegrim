@testable import DapplegrimCore
import AppKit
import SwiftUI
import XCTest
@testable import Dapplegrim

/// What the window shows while a phone's USB mode changes.
@MainActor
final class SwitchingTests: XCTestCase {
    private let ready = Device(serial: "S", state: .ready, model: "edge")
    private struct NoFiles: PhoneFiles {
        func list(_ dir: String) async throws -> [RemoteFile] { [] }
        func makeDirectory(in dir: String, name: String) async throws {}
        func rename(_ file: RemoteFile, to name: String) async throws {}
        func move(_ files: [RemoteFile], to dir: String) async throws {}
        func delete(_ files: [RemoteFile]) async throws {}
        func push(_ local: URL, toDirectory dir: String, name: String, replace: Bool, id: UUID, progress: @escaping @Sendable (Double) -> Void) async throws {}
        func pull(_ remote: String, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {}
        func recover(_ uploads: [UnfinishedUpload]) async throws {}
        func existing(_ dirs: [String]) async throws -> [String] { [] }
        func removableVolumes() async throws -> [String] { [] }
        func recentFiles() async throws -> [RemoteFile] { [] }
        func mediaIDs(directory: String) async throws -> [String: Int] { [:] }
        func thumbnail(_ file: RemoteFile, maxPixel: Int, mediaID: @Sendable () async -> Int?) async throws -> Thumbnail? { nil }
        func space() async throws -> StorageSpace? { StorageSpace(total: 100, free: 25) }
    }

    private func store() -> DeviceStore {
        let s = DeviceStore(defaults: UserDefaults(suiteName: "dapplegrim-switching-" + UUID().uuidString)!)
        s.standIn = { Connection(serial: $0, files: NoFiles(), tools: nil) }
        return s
    }

    func testAPhoneThatVanishesIsExpectedBack() throws {
        let s = store()
        XCTAssertFalse(s.hasLooked)
        s.apply([], []); XCTAssertTrue(s.hasLooked); XCTAssertFalse(s.isSwitching, "nothing was connected")
        s.apply([ready], []); XCTAssertFalse(s.isSwitching)
        s.apply([], []); XCTAssertTrue(s.isSwitching)
        s.apply([], []); XCTAssertTrue(s.isSwitching)
        s.apply([ready], []); XCTAssertFalse(s.isSwitching)
    }

    func testStopsWaitingForAPhoneThatStaysAway() async throws {
        let s = store()
        s.switchingTime = .milliseconds(50)
        s.apply([ready], []); s.apply([], [])
        XCTAssertTrue(s.isSwitching)
        for _ in 0..<100 where s.isSwitching { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(s.isSwitching)
    }

    func testAsksForTheUserWhenThePhoneNeedsThem() throws {
        let s = store()
        s.apply([ready], []); s.apply([], [])
        s.apply([Device(serial: "S", state: .unauthorized, model: nil)], [])
        XCTAssertFalse(s.isSwitching, "the guide says to tap Allow")
    }

    func testFreeSpaceIsShown() async throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "dapplegrim-switching-" + UUID().uuidString)!)
        model.devices.standIn = { Connection(serial: $0, files: NoFiles(), tools: nil) }
        model.devices.apply([ready], [])
        for _ in 0..<100 where model.space == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.space?.used, 0.75)
        model.devices.apply([], []); XCTAssertNil(model.space)
    }

    /// The header is where macOS keeps the title bar, which must not swallow its clicks.
    func testHeaderButtonsTakeClicks() async throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "dapplegrim-switching-" + UUID().uuidString)!)
        model.devices.standIn = { Connection(serial: $0, files: NoFiles(), tools: nil) }
        model.devices.apply([ready], [])
        model.browser.viewMode = .grid
        let host = NSHostingController(rootView: BrowserView(model: model))
        host.sceneBridgingOptions = []
        let w = BrowserWindow(contentViewController: host)
        w.isReleasedWhenClosed = false
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden
        w.setContentSize(NSSize(width: 860, height: 620))
        w.orderFront(nil); defer { w.close() }
        try await Task.sleep(for: .milliseconds(400))
        // Near the top edge, so inside the title bar. Buttons sit in a row, so one of these is List.
        for x in stride(from: 480.0, through: 680, by: 12) where model.browser.viewMode == .grid {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                w.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 620 - 18), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        XCTAssertEqual(model.browser.viewMode, .list)
    }
}
