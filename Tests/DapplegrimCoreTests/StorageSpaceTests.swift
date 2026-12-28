@testable import DapplegrimCore
import XCTest

final class StorageSpaceTests: XCTestCase {
    func testReadsDf() {
        let s = Parse.space("Filesystem     1K-blocks    Used Available Use% Mounted on\n/dev/fuse        6082144 4269632   1670300  72% /storage/emulated\n")
        XCTAssertEqual(s, StorageSpace(total: 6082144 * 1024, free: 1670300 * 1024))
    }
    func testLeavesOutWhatItCannotRead() {
        for text in ["", "df: /sdcard/: Permission denied", "a b c d e f", "x 100 0 200 0% /", "x 0 0 0 0% /"] { XCTAssertNil(Parse.space(text), text) }
    }
}
