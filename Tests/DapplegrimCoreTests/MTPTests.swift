import XCTest
@testable import DapplegrimCore

final class MTPTests: XCTestCase {
    private var fake: FakeMTP!, phone: MTPPhone!, local: URL!

    override func setUp() async throws {
        fake = FakeMTP()
        fake.add(1, "Download"); fake.add(2, "DCIM"); fake.add(3, "Camera", in: 2)
        fake.add(10, "genθ 窓.txt", in: 1, Data("hello".utf8)); fake.add(11, "empty.txt", in: 1, Data())
        phone = MTPPhone(MTPLink { [fake] in fake!.connect() })
        local = FileManager.default.temporaryDirectory.appendingPathComponent("dapplegrim-mtp-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: local) }

    private func fails(_ part: String, line: UInt = #line, _ work: () async throws -> Void) async {
        do { try await work(); XCTFail("should have failed", line: line) } catch { XCTAssertTrue(error.localizedDescription.contains(part), error.localizedDescription, line: line) }
    }
    private var leftInFolder: [String] { (try? FileManager.default.contentsOfDirectory(atPath: local.path)) ?? [] }

    func testListing() async throws {
        let top = try await phone.list("/sdcard"), files = try await phone.list("/sdcard/Download")
        XCTAssertEqual(top.map(\.path), ["/sdcard/Download", "/sdcard/DCIM"]); XCTAssertTrue(top.allSatisfy(\.isDirectory))
        XCTAssertEqual(files.map(\.name), ["genθ 窓.txt", "empty.txt"]); XCTAssertEqual(files.map(\.size), [5, 0])
        XCTAssertEqual(files[0].modified, MTPDate.parse("20261225T101112"))
        let found = try await phone.existing(["/sdcard/DCIM/Camera", "/sdcard/Music", "/sdcard/DCIM"])
        XCTAssertEqual(found, ["/sdcard/DCIM/Camera", "/sdcard/DCIM"])
    }

    /// Phones without the quick way to list a folder are asked about each file.
    func testListingTheSlowWay() async throws {
        fake.operations.remove(0x9805)
        let a = try await phone.list("/sdcard/Download")
        fake.operations.insert(0x9805); fake.refuses = [0x9805]
        let other = MTPPhone(MTPLink { [fake] in fake!.connect() }), b = try await other.list("/sdcard/Download")
        XCTAssertEqual(a.map(\.size), [5, 0]); XCTAssertEqual(a, b)
    }

    func testCopyKeepsEverything() async throws {
        fake.piece = 100_003
        let big = Data((0..<9_000_001).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        fake.add(20, "Trip", in: 1); fake.add(21, "Empty", in: 20); fake.add(22, "a.bin", in: 20, big)
        try await phone.pull("/sdcard/Download/Trip", to: local.appendingPathComponent("Trip")) { _ in }
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("Trip/a.bin")), big)
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.appendingPathComponent("Trip/Empty").path))
        let date = try FileManager.default.attributesOfItem(atPath: local.appendingPathComponent("Trip").path)[.modificationDate] as? Date
        XCTAssertEqual(date, MTPDate.parse("20261225T101112"))
        await fails("already exists") { try await phone.pull("/sdcard/Download/Trip", to: local.appendingPathComponent("Trip")) { _ in } }
        XCTAssertEqual(leftInFolder, ["Trip"])
        fake.operations.remove(0x95C1)
        let older = MTPPhone(MTPLink { [fake] in fake!.connect() })
        try await older.pull("/sdcard/Download/Trip/a.bin", to: local.appendingPathComponent("b.bin")) { _ in }
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("b.bin")), big)
    }

    func testUnpluggingLeavesNothingBehind() async throws {
        fake.piece = 1 << 20
        fake.add(20, "a.bin", in: 1, Data(count: 20_000_000))
        _ = try await phone.list("/sdcard/Download")
        fake.readsLeft = 12
        await fails("stopped responding") { try await phone.pull("/sdcard/Download/a.bin", to: local.appendingPathComponent("a.bin")) { _ in } }
        XCTAssertEqual(leftInFolder, [])
        fake.readsLeft = .max
        let again = try await phone.list("/sdcard/Download")
        XCTAssertEqual(again.count, 3); XCTAssertEqual(fake.opened, 2)
    }

    /// After reconnecting, the same number can mean another file.
    func testNeverGoesOnWithAnotherFile() async throws {
        fake.piece = 1 << 20
        fake.add(20, "a.bin", in: 1, Data(count: 20_000_000))
        let fake = fake!, phone = phone!, to = local.appendingPathComponent("a.bin")
        await fails("stopped responding") {
            try await phone.pull("/sdcard/Download/a.bin", to: to) { _ in
                // Another request loses the connection, and the next one gets it back.
                guard fake.opened == 1 else { return }
                let done = DispatchSemaphore(value: 0)
                Task.detached {
                    fake.readsLeft = 1
                    _ = try? await phone.list("/sdcard/DCIM")
                    fake.readsLeft = .max
                    _ = try? await phone.list("/sdcard/DCIM")
                    done.signal()
                }
                done.wait()
            }
        }
        XCTAssertEqual(fake.opened > 1, true); XCTAssertEqual(leftInFolder, [])
    }

    func testCancelStopsBetweenPieces() async throws {
        fake.piece = 1 << 20
        fake.add(20, "a.bin", in: 1, Data(count: 60_000_000))
        let phone = phone!, to = local.appendingPathComponent("a.bin"), started = expectation(description: "started")
        started.assertForOverFulfill = false
        let copy = Task { try await phone.pull("/sdcard/Download/a.bin", to: to) { _ in started.fulfill(); usleep(20_000) } }
        await fulfillment(of: [started], timeout: 10)
        copy.cancel()
        do { try await copy.value; XCTFail("should have stopped") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(leftInFolder, [])
        let files = try await phone.list("/sdcard/Download"); XCTAssertEqual(files.count, 3); XCTAssertEqual(fake.opened, 1)
    }

    func testFileThatShrankIsAnError() async throws {
        fake.nodes[10]!.claimed = 9
        await fails("changed on the phone") { try await phone.pull("/sdcard/Download/genθ 窓.txt", to: local.appendingPathComponent("a")) { _ in } }
        XCTAssertEqual(leftInFolder, [])
    }

    func testSizesOver4GB() async throws {
        fake.nodes[10]!.claimed = 5_000_000_000
        fake.nodes[4] = .init(name: "top.bin", parent: 0, data: Data(), claimed: 6_000_000_000)
        let inFolder = try await phone.list("/sdcard/Download")[0].size, top = try await phone.list("/sdcard").first { $0.name == "top.bin" }?.size
        XCTAssertEqual(inFolder, 5_000_000_000); XCTAssertEqual(top, 6_000_000_000)
    }

    /// Files can be replaced behind the app's back, and folders get new numbers.
    func testFindsAFolderThatMoved() async throws {
        _ = try await phone.list("/sdcard/Download")
        fake.nodes[1] = nil; fake.nodes[10] = nil
        fake.add(50, "Download"); fake.add(51, "new.txt", in: 50, Data("x".utf8))
        let names = try await phone.list("/sdcard/Download").map(\.name)
        XCTAssertEqual(names, ["new.txt"])
        await fails("no longer on the phone") { _ = try await phone.list("/sdcard/Gone") }
    }

    func testNamesCannotEscapeTheFolder() async throws {
        fake.add(20, "../../evil.txt", in: 1, Data("x".utf8)); fake.add(21, "..", in: 1)
        try await phone.pull("/sdcard/Download", to: local.appendingPathComponent("D")) { _ in }
        XCTAssertEqual(leftInFolder, ["D"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: local.appendingPathComponent("D").path).sorted(), ["empty.txt", "genθ 窓.txt"])
    }

    func testLeftoversAndNonsense() async throws {
        fake.leftovers = FakeMTP.message(2, 0x95C1, 77, Data(count: 500)) + FakeMTP.message(3, 0x2001, 77)
        let names = try await phone.list("/sdcard/Download"); XCTAssertEqual(names.count, 2)
        for junk in [Data(count: 64), Data(repeating: 0xFF, count: 64)] {
            let bad = FakeMTP(); bad.leftovers = junk
            let p = MTPPhone(MTPLink { bad.connect() })
            await fails("stopped responding") { _ = try await p.list("/sdcard") }
            XCTAssertEqual(bad.closed, 1)
        }
    }

    func testLockedPhoneAndMemoryCard() async throws {
        let storages = fake.storages
        fake.storages = []
        await fails("Unlock the phone") { _ = try await phone.list("/sdcard") }
        fake.storages = [(0x0002_0001, "SanDisk/Card")] + storages
        fake.add(30, "song.mp3", Data("la".utf8), storage: 0x0002_0001)
        let volumes = try await phone.removableVolumes(); XCTAssertEqual(volumes, ["/storage/SanDisk-Card"])
        let space = try await phone.space(); XCTAssertEqual(space, StorageSpace(total: 2 << 40, free: 1 << 40))
        let card = try await phone.list(volumes[0]).map(\.path); XCTAssertEqual(card, ["/storage/SanDisk-Card/song.mp3"])
        let main = try await phone.list("/sdcard").count; XCTAssertEqual(main, 2)
    }

    // MARK: Changing files

    private func file(_ name: String, _ size: Int) throws -> URL {
        let u = local.appendingPathComponent(name)
        try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7) }).write(to: u); return u
    }
    private let id = UUID()
    private func send(_ u: URL, _ name: String, replace: Bool = false) async throws {
        try await phone.push(u, toDirectory: "/sdcard/Download", name: name, replace: replace, id: id) { _ in }
    }
    private var start: [String] { ["DCIM/", "DCIM/Camera/", "Download/", "Download/empty.txt=0", "Download/genθ 窓.txt=5"] }

    func testSendFilesAndFolders() async throws {
        let dir = local.appendingPathComponent("Trip")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub/none"), withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: dir.appendingPathComponent("sub/a.txt"))
        try await send(dir, "Trip"); try await send(file("nothing", 0), "nothing")
        XCTAssertEqual(fake.tree, (start + ["Download/Trip/", "Download/Trip/sub/", "Download/Trip/sub/a.txt=3", "Download/Trip/sub/none/", "Download/nothing=0"]).sorted())
        await fails("already exists") { try await self.send(self.file("x", 4), "NOTHING") }
        XCTAssertEqual(fake.nodes.count, 10)
    }

    func testBigFilesGoInPieces() async throws {
        let size = MTPPhone.wholeLimit + 5_000_001, u = local.appendingPathComponent("big")
        var data = Data(count: size); data[size - 1] = 9; data[MTPPhone.wholeLimit] = 7
        try data.write(to: u)
        fake.piece = 1 << 20
        try await send(u, "big.bin")
        XCTAssertEqual(fake.nodes.values.first { $0.name == "big.bin" }?.data, data)
        XCTAssertEqual(fake.log.filter { $0 == 0x95C2 }.count, 10)
    }

    /// The phone has to get as many bytes as it was promised, or it stops answering.
    func testFileThatCannotBeReadWhileSending() async throws {
        struct Gone: Error {}
        let link = MTPLink { [fake] in fake!.connect() }
        try await link.run { s in
            let storage = try s.storages()[0].id, h = try s.create("half", isFolder: false, size: 3_000_000, in: 1, storage: storage)
            var n = 0
            XCTAssertThrowsError(try s.fill(length: 3_000_000) { n += 1; if n > 1 { throw Gone() }; return Data(count: 1_000_000) }) { XCTAssertTrue($0 is Gone) }
            try s.delete(h)
            XCTAssertEqual(try s.children(of: 1, storage: storage).count, 2)
        }
        XCTAssertEqual(fake.opened, 1); XCTAssertGreaterThan(fake.sizes.count, 2)
    }

    func testReplaceSwapsAndPutsBack() async throws {
        fake.refusedNames = ["empty.txt"]
        await fails("refused") { try await self.send(self.file("n", 8), "empty.txt", replace: true) }
        // The original can't get its name back either while that name is refused, so clean-up has to do it later.
        XCTAssertTrue(fake.tree.contains("Download/.dapplegrim-\(id.uuidString).old=0"), "\(fake.tree)")
        fake.refusedNames = []
        let left = UnfinishedUpload(partial: ADB.partialPath(in: "/sdcard/Download", id: id), final: "/sdcard/Download/empty.txt")
        try await phone.recover([left]); XCTAssertEqual(fake.tree, start)
        try await send(file("n", 8), "empty.txt", replace: true)
        XCTAssertEqual(fake.tree, start.map { $0 == "Download/empty.txt=0" ? "Download/empty.txt=8" : $0 })
        try await phone.recover([left]); XCTAssertEqual(fake.nodes.count, 5)
    }

    /// Unplugged at every possible moment: the original or the new file is always there, whole, after the next connection.
    func testUnpluggedAtAnyMomentWhileReplacing() async throws {
        let new = try file("n", 8), left = UnfinishedUpload(partial: ADB.partialPath(in: "/sdcard/Download", id: id), final: "/sdcard/Download/empty.txt")
        fake.piece = 1 << 20
        var kept = 0, replaced = 0
        for reads in 1..<200 {
            let f = FakeMTP(); f.nodes = [1: .init(name: "Download", parent: 0, data: nil), 11: .init(name: "empty.txt", parent: 1, data: Data(count: 3))]
            f.piece = 1 << 20
            let p = MTPPhone(MTPLink { f.connect() })
            f.readsLeft = reads
            var finished = false
            do { try await p.push(new, toDirectory: "/sdcard/Download", name: "empty.txt", replace: true, id: id) { _ in }; finished = true } catch {}
            f.readsLeft = .max
            try await p.recover([left])
            if f.tree == ["Download/", "Download/empty.txt=3"] { kept += 1; XCTAssertFalse(finished) }
            else { XCTAssertEqual(f.tree, ["Download/", "Download/empty.txt=8"], "after \(reads) reads"); replaced += 1 }
            if finished { break }
        }
        XCTAssertGreaterThan(kept, 10); XCTAssertGreaterThan(replaced, 1)
    }

    func testCancelledSendLeavesNothing() async throws {
        let u = local.appendingPathComponent("big"); try Data(count: 80_000_000).write(to: u)
        fake.piece = 1 << 20
        let phone = phone!, id = id, started = expectation(description: "started"); started.assertForOverFulfill = false
        let t = Task { try await phone.push(u, toDirectory: "/sdcard/Download", name: "big", replace: false, id: id) { _ in started.fulfill(); usleep(20_000) } }
        await fulfillment(of: [started], timeout: 10)
        t.cancel()
        do { try await t.value; XCTFail("should have stopped") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(fake.tree, start); XCTAssertEqual(fake.opened, 1)
    }

    func testFoldersRenameAndDelete() async throws {
        try await phone.makeDirectory(in: "/sdcard/Download", name: "New")
        await fails("already exists") { try await phone.makeDirectory(in: "/sdcard/Download", name: "new") }
        await fails("not a valid name") { try await phone.makeDirectory(in: "/sdcard/Download", name: "a/b") }
        await fails("not a valid name") { try await phone.makeDirectory(in: "/sdcard/Download", name: String(repeating: "x", count: 255)) }
        let files = try await phone.list("/sdcard/Download"), new = try XCTUnwrap(files.first { $0.name == "New" }), empty = try XCTUnwrap(files.first { $0.name == "empty.txt" })
        await fails("already exists") { try await phone.rename(new, to: "Empty.txt") }
        try await phone.rename(new, to: "NEW")
        XCTAssertTrue(fake.tree.contains("Download/NEW/"))
        // Another app gives the file on screen a new name, and its old name to something else.
        fake.nodes[11]!.name = "precious.txt"
        try await phone.delete([empty])
        XCTAssertTrue(fake.tree.contains("Download/precious.txt=0"))
        await fails("no longer on the phone") { try await phone.rename(empty, to: "b.txt") }
        try await phone.delete([RemoteFile(path: "/sdcard/DCIM", isDirectory: true, size: 0, modified: .now)])
        XCTAssertEqual(fake.tree, ["Download/", "Download/NEW/", "Download/genθ 窓.txt=5", "Download/precious.txt=0"])
    }

    func testNoSpaceSaysSoBeforeSending() async throws {
        fake.free = 10
        await fails("enough space") { try await self.send(self.file("n", 11), "n") }
        XCTAssertEqual(fake.tree, start)
    }

    func testLinkBackToItselfIsRefused() async throws {
        let dir = local.appendingPathComponent("loop")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("again"), withDestinationURL: dir)
        await fails("link back to itself") { try await self.send(dir, "loop") }
        XCTAssertEqual(fake.tree, start)
    }

    func testReaderNeverRunsPastTheEnd() {
        for n in 0..<40 {
            for fill: UInt8 in [0, 1, 0x40, 0xFF] {
                let d = Data(repeating: fill, count: n)
                var r = MTPReader(d); _ = try? r.list(); _ = try? r.shortList(); _ = try? r.string()
                for type: UInt16 in [0, 1, 8, 9, 11, 0x4001, 0x400A, 0x7FFF, 0xFFFF] { var v = MTPReader(d); _ = try? v.value(type: type) }
            }
        }
    }

    func testDates() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let plain = try XCTUnwrap(MTPDate.parse("20261228T131800", zone: utc))
        XCTAssertEqual(MTPDate.text(plain, zone: utc), "20261228T131800"); XCTAssertEqual(MTPDate.parse("20261228T131800.0Z"), plain); XCTAssertEqual(MTPDate.parse("20261228T190300+0545"), plain)
        XCTAssertNil(MTPDate.parse("")); XCTAssertNil(MTPDate.parse("yesterday"))
    }
}
