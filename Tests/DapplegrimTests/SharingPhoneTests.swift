@testable import DapplegrimCore
import XCTest
@testable import Dapplegrim

/// Which way the app reaches a phone, as its USB mode changes. Nothing here connects to anything.
@MainActor
final class SharingPhoneTests: XCTestCase {
    private var store: DeviceStore!, changes = 0, defaults: UserDefaults!, suite = ""
    private let adb = USBPhone.Interface(cls: 255, sub: 66, proto: 1, name: "ADB Interface"), mtp = USBPhone.Interface(cls: 255, sub: 255, proto: 0, name: "MTP")

    override func setUp() async throws {
        suite = "dapplegrim-sharing-" + UUID().uuidString; defaults = UserDefaults(suiteName: suite)
        store = DeviceStore(defaults: defaults); changes = 0
        store.share = { _ in MTPPhone(MTPLink { throw MTPError.broken("no cable in tests") }) }
        store.onChange = { [weak self] in self?.changes += 1 }
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }
    private func phone(_ interfaces: USBPhone.Interface...) throws -> USBPhone {
        try XCTUnwrap(USBPhone(vendor: 0x22b8, product: "motorola edge 60 pro", serial: "B", interfaces: interfaces))
    }

    /// Someone who only moves files needs neither adb nor USB debugging, and no reminder about them.
    func testFileTransferIsEnough() throws {
        store.apply([], [try phone(mtp)])
        XCTAssertNil(store.adb)
        XCTAssertEqual(store.current?.name, "motorola edge 60 pro"); XCTAssertEqual(store.connection?.serial, "B"); XCTAssertNil(store.connection?.tools)
        XCTAssertNil(store.unlisted); XCTAssertNil(store.notice); XCTAssertFalse(store.sawDebugging); XCTAssertEqual(changes, 1)
        let first = store.connection?.files as? MTPPhone
        store.apply([], [try phone(mtp)])
        XCTAssertTrue(store.connection?.files as? MTPPhone === first, "connected again for no reason"); XCTAssertEqual(changes, 1)
        store.apply([], [])
        XCTAssertNil(store.connection); XCTAssertEqual(changes, 2)
    }

    func testPrefersDebugging() throws {
        store.locateADB()
        try XCTSkipIf(store.adb == nil, "needs adb")
        store.apply([], [try phone(mtp)]); XCTAssertNil(store.connection?.tools); XCTAssertNotNil(store.connection)
        // Debugging was switched on: adb doesn't list the phone yet, then waits for Allow, then is ready.
        store.apply([], [try phone(mtp, adb)]); XCTAssertNil(store.connection); XCTAssertTrue(store.sawDebugging)
        store.apply([Device(serial: "B", state: .unauthorized, model: nil)], [try phone(mtp, adb)])
        XCTAssertNil(store.connection); XCTAssertNotNil(store.awaitingApproval)
        store.apply([Device(serial: "B", state: .ready, model: "edge")], [try phone(mtp, adb)])
        XCTAssertNotNil(store.connection?.tools); XCTAssertEqual(store.all.count, 1)
        // And straight back, without the phone disappearing in between.
        let before = changes
        store.apply([], [try phone(mtp)])
        XCTAssertNotNil(store.connection); XCTAssertNil(store.connection?.tools); XCTAssertEqual(changes, before + 1)
    }

    /// An adb that doesn't answer must not keep phones from showing up, or leave an unplugged one on screen.
    func testBrokenADBDoesNotHidePhones() throws {
        let listed = [Device(serial: "B", state: .ready, model: "edge")]
        XCTAssertEqual(store.heard(listed), listed)
        XCTAssertEqual(store.heard(nil), listed, "one missed answer is a blip"); XCTAssertFalse(store.adbIsDown)
        XCTAssertEqual(store.heard(nil), []); XCTAssertTrue(store.adbIsDown)
        XCTAssertEqual(store.heard(listed), listed); XCTAssertFalse(store.adbIsDown)

        store.locateADB()
        try XCTSkipIf(store.adb == nil, "needs adb")
        // With debugging on, the phone normally waits for adb to list it. Not when adb is down.
        store.apply(store.heard([]), [try phone(mtp, adb)]); XCTAssertNil(store.connection)
        _ = store.heard(nil)
        store.apply(store.heard(nil), [try phone(mtp, adb)])
        XCTAssertNotNil(store.connection); XCTAssertNil(store.connection?.tools); XCTAssertNotNil(store.notice)
        // adb answering again must not cut off a copy that is going on without it.
        var copying = true
        store.isBusy = { copying }
        let ready = [Device(serial: "B", state: .ready, model: "edge")]
        store.apply(store.heard(ready), [try phone(mtp, adb)]); XCTAssertNil(store.connection?.tools); XCTAssertNotNil(store.connection)
        copying = false
        store.apply(store.heard(ready), [try phone(mtp, adb)]); XCTAssertNotNil(store.connection?.tools); XCTAssertFalse(store.adbIsDown)
        _ = store.heard(nil)
        store.apply(store.heard(nil), [])
        XCTAssertNil(store.connection, "unplugged")
    }

    /// Choosing "Just move files" is enough, even with USB debugging left on and never allowed.
    func testJustMovingFilesDoesNotWaitForAllow() throws {
        store.locateADB()
        try XCTSkipIf(store.adb == nil, "needs adb")
        let waiting = Device(serial: "B", state: .unauthorized, model: nil), both = try phone(mtp, adb)
        XCTAssertEqual(store.way, .files)
        store.apply([waiting], [both]); XCTAssertEqual(store.way, .everything); XCTAssertNil(store.connection)
        store.way = .files
        store.apply([waiting], [both])
        XCTAssertNotNil(store.connection); XCTAssertNil(store.connection?.tools); XCTAssertEqual(store.all.count, 1); XCTAssertNil(store.notice)
        // Allowed after all, so there is more to offer.
        store.apply([Device(serial: "B", state: .ready, model: "edge")], [both]); XCTAssertNotNil(store.connection?.tools)
        XCTAssertEqual(DeviceStore(defaults: defaults).way, .files, "the choice was not remembered")
    }

    /// The guide opened from the menu stays until USB debugging works, and doesn't change what was chosen.
    func testAddingDebuggingLater() throws {
        store.locateADB()
        try XCTSkipIf(store.adb == nil, "needs adb")
        store.way = .files
        store.apply([], [try phone(mtp)])
        store.setUpDebugging(); XCTAssertEqual(store.way, .everything); XCTAssertEqual(store.brand, "Motorola"); XCTAssertTrue(store.debuggingPhones.isEmpty)
        store.apply([], []); store.apply([], [try phone(mtp)]); XCTAssertTrue(store.isSettingUp)
        store.apply([Device(serial: "B", state: .unauthorized, model: nil)], [try phone(mtp, adb)]); XCTAssertTrue(store.isSettingUp); XCTAssertNotNil(store.awaitingApproval)
        store.apply([Device(serial: "B", state: .ready, model: "edge")], [try phone(mtp, adb)])
        XCTAssertFalse(store.isSettingUp); XCTAssertEqual(store.way, .files); XCTAssertNotNil(store.connection?.tools)
        store.setUpDebugging(); store.isSettingUp = false; XCTAssertEqual(store.way, .files)
    }

    func testWithoutADBDebuggingDoesNotGetInTheWay() throws {
        store.apply([], [try phone(mtp, adb)])
        XCTAssertNotNil(store.connection); XCTAssertNil(store.connection?.tools)
    }
}
