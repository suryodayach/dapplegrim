@testable import DapplegrimCore
import XCTest
@testable import Dapplegrim

/// Which way the app reaches a phone, as its USB mode changes. Nothing here connects to anything.
@MainActor
final class SharingPhoneTests: XCTestCase {
    private var store: DeviceStore!, changes = 0
    private let adb = USBPhone.Interface(cls: 255, sub: 66, proto: 1, name: "ADB Interface"), mtp = USBPhone.Interface(cls: 255, sub: 255, proto: 0, name: "MTP")

    override func setUp() async throws {
        store = DeviceStore(); changes = 0
        store.share = { _ in MTPPhone(MTPLink { throw MTPError.broken("no cable in tests") }) }
        store.onChange = { [weak self] in self?.changes += 1 }
    }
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

    func testWithoutADBDebuggingDoesNotGetInTheWay() throws {
        store.apply([], [try phone(mtp, adb)])
        XCTAssertNotNil(store.connection); XCTAssertNil(store.connection?.tools)
    }
}
