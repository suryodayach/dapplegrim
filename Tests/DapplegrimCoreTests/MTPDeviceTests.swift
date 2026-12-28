import CryptoKit
import XCTest
@testable import DapplegrimCore

/// Only reads. Opt in with DAPPLEGRIM_TEST_MTP=<serial>, with File transfer and USB debugging both on,
/// so that everything can be compared with what adb says.
final class MTPDeviceTests: XCTestCase {
    private var phone: MTPPhone!, adb: ADBPhone!

    override func setUp() async throws {
        guard let s = ProcessInfo.processInfo.environment["DAPPLEGRIM_TEST_MTP"] else { throw XCTSkip("DAPPLEGRIM_TEST_MTP is not set") }
        phone = MTPPhone(serial: s)
        adb = ADBPhone(adb: try XCTUnwrap(ADB.locate()), serial: s)
    }
    override func tearDown() async throws { await phone?.close() }

    private func time<T>(_ what: String, _ work: () async throws -> T) async rethrows -> T {
        let start = Date(), r = try await work()
        print("MTP \(what): \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
        return r
    }

    func testFoldersMatchADB() async throws {
        let dirs = try await time("find shortcuts") { try await phone.existing(["/sdcard/Download", "/sdcard/DCIM/Camera", "/sdcard/Pictures", "/sdcard/Nothing here"]) }
        XCTAssertFalse(dirs.contains("/sdcard/Nothing here"))
        for dir in ["/sdcard"] + dirs {
            let a = try await adb.list(dir), m = try await time("list \(dir)") { try await phone.list(dir) }
            let mine = Dictionary(m.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            var missing = 0, size = 0, date = 0
            for f in a {
                guard let g = mine[f.path], g.isDirectory == f.isDirectory else { missing += 1; continue }
                if !f.isDirectory { if g.size != f.size { size += 1 }; if abs(g.modified.timeIntervalSince(f.modified)) > 1 { date += 1 } }
            }
            print("MTP   adb \(a.count), mtp \(m.count), missing \(missing), other size \(size), other date \(date)")
            XCTAssertEqual([missing, size, date], [0, 0, 0], dir)
        }
        let volumes = (try await phone.removableVolumes().count, try await adb.removableVolumes().count)
        XCTAssertEqual(volumes.0, volumes.1)
    }

    func testRecentFilesMatchADB() async throws {
        let m = try await time("recent files") { try await phone.recentFiles() }, a = try await adb.recentFiles()
        XCTAssertEqual(Set(m.map(\.path)), Set(a.map(\.path)))
    }

    func testPicturesAndCopies() async throws {
        let dir = "/sdcard/DCIM/Camera"
        let files = try await phone.list(dir).sorted { $0.modified > $1.modified }
        for kind in [FileKind.image, .video] {
            let some = Array(files.filter { $0.kind == kind }.prefix(8))
            let made = try await time("\(some.count) \(kind) thumbnails") { () -> Int in
                var n = 0
                for f in some { if let t = try await phone.thumbnail(f, maxPixel: 480, mediaID: { nil }) { n += 1; print("MTP   \(kind) \(t.image.width)x\(t.image.height)") } }
                return n
            }
            print("MTP   made \(made) of \(some.count) for \(kind)")
        }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("dapplegrim-mtp-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: local) }
        let downloads = try await phone.list("/sdcard/Download")
        let biggest = try XCTUnwrap(downloads.filter { !$0.isDirectory && $0.size < 500_000_000 }.max { $0.size < $1.size })
        for (n, f) in [biggest, try XCTUnwrap(files.first { $0.kind == .image })].enumerated() {
            let a = local.appendingPathComponent("a\(n)"), m = local.appendingPathComponent("m\(n)")
            let start = Date()
            try await phone.pull(f.path, to: m) { _ in }
            print("MTP copy \(f.size / 1_000_000) MB at \(Int(Double(f.size) / 1e6 / Date().timeIntervalSince(start))) MB/s")
            try await adb.pull(f.path, to: a) { _ in }
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: a, options: .mappedIfSafe)), SHA256.hash(data: try Data(contentsOf: m, options: .mappedIfSafe)))
        }
    }
}
