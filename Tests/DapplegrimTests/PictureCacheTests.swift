import AppKit
import XCTest
@testable import Dapplegrim

final class PictureCacheTests: XCTestCase {
    func testDropsTheLeastRecentlyUsed() {
        var c = PictureCache(limit: 100)
        for k in ["a", "b", "c", "d"] { c.set(k, NSImage(), cost: 25) }
        XCTAssertNotNil(c.get("a"))
        c.set("e", NSImage(), cost: 25)
        XCTAssertNil(c.get("b")); XCTAssertNil(c.get("c"))
        for k in ["a", "d", "e"] { XCTAssertNotNil(c.get(k), k) }
        XCTAssertEqual(c.total, 75)
        c.set("a", NSImage(), cost: 10); XCTAssertEqual(c.total, 60)
        c.set("big", NSImage(), cost: 500); XCTAssertNotNil(c.get("big"), "the newest always stays"); XCTAssertEqual(c.total, 500)
    }
}
