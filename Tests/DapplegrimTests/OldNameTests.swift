import XCTest
@testable import Dapplegrim

final class OldNameTests: XCTestCase {
    private let old = "dapplegrim-test-old-" + UUID().uuidString, new = "dapplegrim-test-new-" + UUID().uuidString
    private let support = FileManager.default.temporaryDirectory.appendingPathComponent("dapplegrim-test-" + UUID().uuidString)
    private var defaults: UserDefaults { UserDefaults(suiteName: new)! }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDown() {
        for name in [old, new] { UserDefaults.standard.removePersistentDomain(forName: name) }
        try? FileManager.default.removeItem(at: support)
    }

    func testBringsOverSettingsAndToolsOnce() throws {
        let tools = support.appendingPathComponent("Droidferry/platform-tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        try Data("adb".utf8).write(to: tools.appendingPathComponent("adb"))
        UserDefaults.standard.setPersistentDomain(["phoneBrand": "Motorola", "sort": "name"], forName: old)
        defaults.set("date", forKey: "sort")

        OldName.bringOver(from: old, to: defaults, support: support)
        XCTAssertEqual(defaults.string(forKey: "phoneBrand"), "Motorola")
        XCTAssertEqual(defaults.string(forKey: "sort"), "date", "A setting made under the new name wins")
        XCTAssertTrue(FileManager.default.fileExists(atPath: support.appendingPathComponent("Dapplegrim/platform-tools/adb").path))

        defaults.removeObject(forKey: "phoneBrand")
        OldName.bringOver(from: old, to: defaults, support: support)
        XCTAssertNil(defaults.string(forKey: "phoneBrand"), "Only the first launch brings settings over")
    }

    func testNothingToBringOver() {
        OldName.bringOver(from: old, to: defaults, support: support)
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.appendingPathComponent("Dapplegrim").path))
    }
}
