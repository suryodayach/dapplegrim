import XCTest
@testable import Dapplegrim

@MainActor
final class UpdateCheckTests: XCTestCase {
    private var suite = "", defaults: UserDefaults!
    private var newest = "0.3.0", asked = 0

    override func setUp() { suite = "dapplegrim-update-" + UUID().uuidString; defaults = UserDefaults(suiteName: suite) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func make(_ current: String?) -> UpdateCheck {
        UpdateCheck(defaults: defaults, current: current, fetch: { self.asked += 1; return self.newest })
    }

    func testComparesVersionsByNumber() {
        XCTAssertTrue(UpdateCheck.isNewer("0.10.0", than: "0.9.1"))
        XCTAssertFalse(UpdateCheck.isNewer("0.2.0", than: "0.2.0"))
        XCTAssertFalse(UpdateCheck.isNewer("0.1.9", than: "0.2.0"))
        XCTAssertEqual(try UpdateCheck.version(fromTag: "v0.2.0"), "0.2.0")
        XCTAssertThrowsError(try UpdateCheck.version(fromTag: "latest\nnews"))
    }

    func testAsksOnceADayAndRemembersTheAnswer() async {
        let u = make("0.2.0"), start = Date()
        await u.checkIfDue(now: start)
        XCTAssertEqual(u.available, "0.3.0")
        await u.checkIfDue(now: start.addingTimeInterval(3600)); XCTAssertEqual(asked, 1)
        await u.checkIfDue(now: start.addingTimeInterval(25 * 3600)); XCTAssertEqual(asked, 2)
        XCTAssertEqual(make("0.2.0").available, "0.3.0", "still there after a restart")
        XCTAssertNil(make("0.3.0").available, "gone once updated")
    }

    func testPuttingOffLastsUntilTheNextVersion() async throws {
        let u = make("0.2.0")
        try await u.check(); u.putOff()
        XCTAssertNil(u.available)
        let again = try await u.check()
        XCTAssertEqual(again, "0.3.0", "the menu command still says so"); XCTAssertNil(u.available)
        newest = "0.3.1"
        try await u.check(); XCTAssertEqual(u.available, "0.3.1")
    }

    func testAFailedCheckIsTriedAgain() async {
        let u = UpdateCheck(defaults: defaults, current: "0.2.0", fetch: { throw URLError(.notConnectedToInternet) })
        await u.checkIfDue()
        XCTAssertNil(u.available); XCTAssertNil(defaults.object(forKey: "lastUpdateCheck"))
    }
}
