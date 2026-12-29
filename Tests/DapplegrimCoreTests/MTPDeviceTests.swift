import CryptoKit
import XCTest
@testable import DapplegrimCore

/// Opt in with DAPPLEGRIM_TEST_MTP=<serial>, with File transfer and USB debugging both on, so that everything
/// can be compared with what adb says. This one only reads.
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

/// Changes things, but only inside one new folder on the phone, removed afterwards.
final class MTPWriteTests: XCTestCase {
    private var phone: MTPPhone!, adb: ADB!, serial = "", remote = "", local: URL!

    override func setUp() async throws {
        guard let s = ProcessInfo.processInfo.environment["DAPPLEGRIM_TEST_MTP"] else { throw XCTSkip("DAPPLEGRIM_TEST_MTP is not set") }
        serial = s; phone = MTPPhone(serial: s); adb = try XCTUnwrap(ADB.locate())
        let name = "dapplegrim-mtp-test-" + UUID().uuidString
        try await phone.makeDirectory(in: "/sdcard", name: name)
        remote = "/sdcard/" + name
        local = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        await phone?.close()
        guard !remote.isEmpty else { return }
        _ = try await adb.shell(serial, "rm -rf \(Parse.quote(remote))")
        try? FileManager.default.removeItem(at: local)
    }

    private func random(_ name: String, _ size: Int) throws -> URL {
        let u = local.appendingPathComponent(name), block = Data((0..<(1 << 20) + 7).map { _ in UInt8.random(in: 0...255) })
        FileManager.default.createFile(atPath: u.path, contents: nil)
        let h = try FileHandle(forWritingTo: u); defer { try? h.close() }
        var left = size
        while left > 0 { try h.write(contentsOf: block.prefix(left)); left -= block.count }
        return u
    }
    private func hash(_ u: URL) throws -> String { SHA256.hash(data: try Data(contentsOf: u, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined() }
    private func sh(_ script: String) async throws -> String { try await adb.check(serial, "cd \(Parse.quote(remote)) && \(script)", timeout: 120) }
    private func push(_ u: URL, _ name: String, replace: Bool = false) async throws {
        try await phone.push(u, toDirectory: remote, name: name, replace: replace, id: UUID()) { _ in }
    }

    /// Sizes around the edges of a USB packet, a read and a piece, where a mistake would hang or cut a file short.
    func testEverySizeArrivesWhole() async throws {
        let mb = 1 << 20, limit = MTPPhone.wholeLimit
        for size in [0, 1, 499, 500, 501, 512, 1012, 16372, 16384, mb - 12, mb, limit, limit + 1, limit + 8 * mb] {
            let u = try random("s", size), start = Date()
            try await push(u, "\(size).bin")
            let theirs = try await sh("sha256sum \(size).bin | cut -c1-64").trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertEqual(theirs, try hash(u), "\(size)")
            if size >= limit { print("MTP sent \(size / 1_000_000) MB at \(Int(Double(size) / 1e6 / Date().timeIntervalSince(start))) MB/s, checked") }
        }
        let left = try await sh("ls -A | grep -c dapplegrim; true"); XCTAssertEqual(left.trimmingCharacters(in: .whitespacesAndNewlines), "0")
    }

    func testFoldersNamesDatesAndGallery() async throws {
        let tree = local.appendingPathComponent("tree")
        try FileManager.default.createDirectory(at: tree.appendingPathComponent("sub/none"), withIntermediateDirectories: true)
        for name in ["it's $HOME `x`.txt", "नमस्ते 🎉.txt", "-rf.txt", "two  spaces.txt"] { try Data(name.utf8).write(to: tree.appendingPathComponent("sub/" + name)) }
        for i in 0..<200 { try Data("\(i)".utf8).write(to: tree.appendingPathComponent("\(i).txt")) }
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: tree.appendingPathComponent("7.txt").path)
        let start = Date()
        try await push(tree, "tree")
        print("MTP sent 204 small files in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        let back = local.appendingPathComponent("back")
        try await adb.pull(serial, remote: remote + "/tree", to: back, replace: false) { _ in }
        for sub in try FileManager.default.subpathsOfDirectory(atPath: tree.path) {
            var isDir: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: back.appendingPathComponent(sub).path, isDirectory: &isDir), sub)
            if !isDir.boolValue { XCTAssertEqual(try Data(contentsOf: back.appendingPathComponent(sub)), try Data(contentsOf: tree.appendingPathComponent(sub)), sub) }
        }
        let listed = try await adb.list(serial, remote + "/tree").first { $0.name == "7.txt" }
        print("MTP date kept: \(listed?.modified == old)"); XCTAssertEqual(listed?.modified, old)

        let picture = local.appendingPathComponent("p.png")
        let c = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let d = CGImageDestinationCreateWithURL(picture as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, nil); XCTAssertTrue(CGImageDestinationFinalize(d))
        try await push(picture, "p.png")
        var ids: [String: Int] = [:]
        for _ in 0..<20 where ids["p.png"] == nil { ids = try await adb.mediaIDs(serial, directory: remote); try await Task.sleep(for: .milliseconds(300)) }
        XCTAssertNotNil(ids["p.png"], "the phone's gallery doesn't know about the picture")
        XCTAssertFalse(ids.keys.contains { $0.hasPrefix(".dapplegrim") }, "\(ids.keys)")
    }

    func testReplaceRenameDeleteAndConflict() async throws {
        let a = try random("a", 1000), b = try random("b", 2000)
        try await push(a, "f.bin"); try await push(b, "f.bin", replace: true)
        var size = try await sh("stat -c %s f.bin"); XCTAssertEqual(size, "2000\n")
        do { try await push(a, "F.BIN"); XCTFail("should have failed") } catch { XCTAssertEqual(error as? ADBError, .alreadyExists("F.BIN")) }
        var f = try await phone.list(remote)[0]
        try await phone.rename(f, to: "F.bin"); size = try await sh("ls -A"); XCTAssertEqual(size, "F.bin\n")
        f = try await phone.list(remote)[0]
        try await phone.rename(f, to: "g.bin")
        try await phone.makeDirectory(in: remote, name: "dir"); try await phone.makeDirectory(in: remote + "/dir", name: "inner")
        try await push(a, "folder.bin"); _ = try await sh("cp g.bin dir/inner/x")
        // Changed behind the app's back.
        _ = try await sh("mv g.bin h.bin"); try await Task.sleep(for: .milliseconds(500))
        let names = try await phone.list(remote).map(\.name).sorted(); XCTAssertEqual(names, ["dir", "folder.bin", "h.bin"])
        try await phone.delete(try await phone.list(remote))
        size = try await sh("ls -A"); XCTAssertEqual(size, "")
    }

    /// Whether a real phone moves things when asked: into a folder, with what is inside, and to the top of its storage and back.
    func testMoveBetweenFolders() async throws {
        let a = try random("a", 70_000), tag = (remote as NSString).lastPathComponent + ".bin"
        for dir in ["from", "to"] { try await phone.makeDirectory(in: remote, name: dir) }
        try await phone.makeDirectory(in: remote + "/from", name: "album")
        for (dir, name) in [("/from", "it's a.bin"), ("/from", "clash.bin"), ("/from", tag), ("/to", "CLASH.bin"), ("/from/album", "inside.bin")] {
            try await phone.push(a, toDirectory: remote + dir, name: name, replace: false, id: UUID()) { _ in }
        }
        func pick(_ dir: String, _ names: String...) async throws -> [RemoteFile] { try await phone.list(remote + dir).filter { names.contains($0.name) } }
        try await phone.move(try await pick("/from", "it's a.bin", "album"), to: remote + "/to")
        var seen = try await sh("find . | sort")
        XCTAssertEqual(seen, ".\n./from\n./from/clash.bin\n./from/\(tag)\n./to\n./to/CLASH.bin\n./to/album\n./to/album/inside.bin\n./to/it's a.bin\n")
        let size = try await sh("stat -c %s to/album/inside.bin \"to/it's a.bin\""); XCTAssertEqual(size, "70000\n70000\n")
        let listed = try await phone.list(remote + "/to").map(\.name).sorted(); XCTAssertEqual(listed, ["CLASH.bin", "album", "it's a.bin"])

        // Nothing already there is replaced, and a folder can't go into itself.
        do { try await phone.move(try await pick("/from", "clash.bin"), to: remote + "/to"); XCTFail("expected a conflict") } catch { XCTAssertEqual(error as? ADBError, .alreadyExists("clash.bin")) }
        do { try await phone.move(try await pick("", "to"), to: remote + "/to/album"); XCTFail("moved into itself") } catch { XCTAssertEqual(error as? ADBError, .failed("“to” can’t be moved into itself.")) }

        // The top of the storage is asked for in another way than any folder.
        do {
            try await phone.move(try await pick("/from", tag), to: "/sdcard")
            var top = try await adb.check(serial, "stat -c %s /sdcard/\(tag)"); XCTAssertEqual(top, "70000\n")
            try await phone.move(try await phone.list("/sdcard").filter { $0.name == tag }, to: remote + "/to/album")
            top = try await adb.check(serial, "ls /sdcard/\(tag) 2>/dev/null; true"); XCTAssertEqual(top, "")
        } catch { _ = try? await adb.shell(serial, "rm -f /sdcard/\(tag)"); throw error }
        seen = try await sh("find . | sort")
        XCTAssertEqual(seen, ".\n./from\n./from/clash.bin\n./to\n./to/CLASH.bin\n./to/album\n./to/album/\(tag)\n./to/album/inside.bin\n./to/it's a.bin\n")
    }

    /// Where 32-bit sizes and positions run out. Slow, so it needs DAPPLEGRIM_TEST_BIG as well.
    func testOver4GBBothWays() async throws {
        guard ProcessInfo.processInfo.environment["DAPPLEGRIM_TEST_BIG"] != nil else { throw XCTSkip("DAPPLEGRIM_TEST_BIG is not set") }
        let u = local.appendingPathComponent("huge"), size: UInt64 = 1 << 32 + 9_000_001, back = local.appendingPathComponent("back")
        FileManager.default.createFile(atPath: u.path, contents: nil)
        let h = try FileHandle(forWritingTo: u)
        // Mostly empty, so it takes no space on the Mac, with marks on both sides of 4 GB.
        for at in stride(from: UInt64(0), to: size, by: 300_000_007) + [1 << 32 - 3, 1 << 32 + 5, size - 9] { try h.seek(toOffset: at); try h.write(contentsOf: Data("\(at)".utf8.prefix(8))) }
        try h.truncate(atOffset: size); try h.close()
        var start = Date()
        try await push(u, "huge"); print("MTP sent over 4 GB in \(Int(Date().timeIntervalSince(start))) s")
        let sizeThere = try await sh("stat -c %s huge"); XCTAssertEqual(sizeThere, "\(size)\n")
        let theirs = try await sh("sha256sum huge | cut -c1-64").trimmingCharacters(in: .whitespacesAndNewlines), mine = try hash(u)
        XCTAssertEqual(theirs, mine)
        start = Date()
        try await phone.pull(remote + "/huge", to: back) { _ in }; print("MTP got over 4 GB back in \(Int(Date().timeIntervalSince(start))) s")
        XCTAssertEqual(try hash(back), mine)
    }

    func testCancelAndBrowseWhileSending() async throws {
        let u = try random("big", 200 << 20), phone = phone!, remote = remote, at = expectation(description: "started"); at.assertForOverFulfill = false
        let t = Task { try await phone.push(u, toDirectory: remote, name: "big", replace: false, id: UUID()) { if $0 > 0.2 { at.fulfill() } } }
        await fulfillment(of: [at], timeout: 60)
        var start = Date()
        _ = try await phone.list("/sdcard/Download"); print("MTP opened a folder during a copy in \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
        start = Date(); t.cancel()
        do { try await t.value; XCTFail("should have stopped") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        print("MTP cancelled in \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
        let left = try await sh("ls -A"); XCTAssertEqual(left, "")
    }
}
