@testable import DapplegrimCore
import SwiftUI
import XCTest
@testable import Dapplegrim

/// The app with a phone that isn't reached through adb: a folder on the Mac stands in for it.
@MainActor
final class PhoneWithoutDebuggingTests: XCTestCase {
    private var folder: URL!, model: AppModel!, defaults: UserDefaults!, suite = ""

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("dapplegrim-standin-" + UUID().uuidString)
        for d in ["phone/sdcard/Download", "mac"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        suite = "dapplegrim-standin-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        model = AppModel(defaults: defaults)
        let phone = FolderPhone(root: folder.appendingPathComponent("phone"))
        model.devices.standIn = { Connection(serial: $0, files: phone, tools: nil) }
        model.devices.apply([Device(serial: "S", state: .ready, model: "edge")], [])
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }
    private func onPhone(_ path: String) -> URL { folder.appendingPathComponent("phone" + path) }

    func testDoneWithASelectionUntilItIsClickedAgain() async throws {
        for n in ["a.txt", "b.txt", "c.txt"] { try Data(n.utf8).write(to: onPhone("/sdcard/Download/" + n)) }
        let b = model.browser
        b.go("/sdcard/Download")
        try await wait("files") { b.visibleCount == 3 }
        b.selection = ["/sdcard/Download/a.txt", "/sdcard/Download/b.txt"]
        model.spend([b.selected[0]]); XCTAssertFalse(b.isSpent, "that was another file")
        model.spend(b.selected); XCTAssertTrue(b.isSpent)
        b.reload()
        try FileManager.default.removeItem(at: onPhone("/sdcard/Download/b.txt"))
        try await wait("reload") { b.selection.count == 1 }
        XCTAssertTrue(b.isSpent, "a refresh is not a click")
        b.selection = ["/sdcard/Download/c.txt"]; XCTAssertFalse(b.isSpent)
    }

    func testDoubleClickLeavesAppsAndUnknownFilesAlone() {
        for name in ["big.apk", "all.zip", "data.bin", "noextension"] {
            let f = RemoteFile(path: "/sdcard/Download/" + name, isDirectory: false, size: 1, modified: .now)
            model.openFromClick(f)
            XCTAssertEqual(model.unopened, f); XCTAssertTrue(model.transfers.all.isEmpty, name)
        }
        model.openFromClick(RemoteFile(path: "/sdcard/Download", isDirectory: true, size: 0, modified: .now))
        XCTAssertNil(model.unopened); XCTAssertEqual(model.browser.path, "/sdcard/Download")
    }

    func testCopiesCanBeTakenBackUnlessTheyReplacedSomething() async throws {
        let a = folder.appendingPathComponent("mac/new.txt")
        try Data("new".utf8).write(to: a)
        model.upload([a], to: "/sdcard/Download")
        try await wait("upload") { self.model.transfers.all.first?.state == .done }
        let t = model.transfers.all[0]
        guard case .phone(let serial, let file)? = t.copy else { return XCTFail("nothing to take back") }
        XCTAssertEqual(file.path, "/sdcard/Download/new.txt")
        model.remove([], [serial: [file]], of: t.trip)
        try await wait("removal") { !FileManager.default.fileExists(atPath: self.onPhone("/sdcard/Download/new.txt").path) }
        XCTAssertTrue(model.transfers.all.isEmpty); XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
    }

    func testBrowseSendAndSave() async throws {
        XCTAssertNil(model.devices.adb)
        try await wait("shortcuts") { self.model.shortcuts == [AppModel.downloads] }
        let file = folder.appendingPathComponent("mac/a.txt")
        try Data("hello".utf8).write(to: file)
        model.browser.go(AppModel.downloads)
        model.upload([file], to: AppModel.downloads)
        try await wait("upload") { self.model.browser.sections.flatMap(\.files).map(\.name) == ["a.txt"] }
        XCTAssertEqual(try Data(contentsOf: onPhone("/sdcard/Download/a.txt")), Data("hello".utf8))

        let item = try XCTUnwrap(model.browser.item(model.browser.sections[0].files[0]))
        let back = folder.appendingPathComponent("mac/back.txt")
        model.download(item, to: back)
        try await wait("download") { self.model.transfers.activeCount == 0 }
        XCTAssertEqual(try Data(contentsOf: back), Data("hello".utf8))
    }

    /// Installing needs USB debugging, so an app is copied without asking. A question would hang this test.
    func testAppIsCopiedWithoutAsking() async throws {
        let apk = folder.appendingPathComponent("mac/game.apk")
        try Data("apk".utf8).write(to: apk)
        model.quickSend([apk])
        try await wait("copy") { FileManager.default.fileExists(atPath: self.onPhone("/sdcard/Download/game.apk").path) }
        try await wait("transfer") { self.model.transfers.activeCount == 0 }
        XCTAssertFalse(model.transfers.all.contains { $0.kind == .install })
    }

    func testFilesAppearOnceUnlocked() async throws {
        let lock = Lock(), phone = FolderPhone(root: folder.appendingPathComponent("phone"), lock: lock)
        lock.isLocked = true
        model.unlockPause = .milliseconds(20)
        model.devices.standIn = { Connection(serial: $0, files: phone, tools: nil) }
        model.devices.apply([], []); model.devices.apply([Device(serial: "L", state: .ready, model: "edge")], [])
        try await wait("message") { self.model.browser.loadError == "Unlock the phone to see its files." }
        lock.isLocked = false
        try await wait("files") { self.model.browser.loadError == nil && self.model.browser.sections.flatMap(\.files).map(\.name) == ["Download"] && self.model.shortcuts == [AppModel.downloads] }
    }

    private func names(_ dir: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: onPhone(dir).path)) ?? []).sorted() }
    private func fill(_ names: String...) throws {
        for n in names {
            if n.hasSuffix("/") { try FileManager.default.createDirectory(at: onPhone("/sdcard/Download/" + n), withIntermediateDirectories: true) }
            else { try Data(n.utf8).write(to: onPhone("/sdcard/Download/" + n)) }
        }
    }

    func testMovingFilesToAnotherFolder() async throws {
        try fill("a.txt", "b.txt", "sub/", "sub/b.txt")
        let b = model.browser
        b.go("/sdcard/Download")
        try await wait("files") { b.visibleCount == 3 }
        b.selection = ["/sdcard/Download/a.txt"]
        model.startMoving(b.selected)
        XCTAssertTrue(b.isSpent); XCTAssertFalse(model.canMoveHere, "it is already here")
        b.go("/sdcard/Download/sub")
        XCTAssertTrue(model.canMoveHere)
        model.moveHere()
        XCTAssertNil(model.moving)
        try await wait("the move") { self.names("/sdcard/Download/sub") == ["a.txt", "b.txt"] && b.visibleCount == 2 }
        XCTAssertEqual(names("/sdcard/Download"), ["b.txt", "sub"])

        // Nothing already there is replaced, and a folder can't go into itself.
        b.go("/sdcard/Download")
        try await wait("files") { b.visibleCount == 2 }
        let files = b.sections.flatMap(\.files), other = try XCTUnwrap(files.first { $0.name == "b.txt" }), sub = try XCTUnwrap(files.first { $0.name == "sub" })
        model.move([other], to: sub.path, on: "T"); XCTAssertNil(model.message, "that was another phone")
        model.move([other], to: sub.path, on: "S")
        try await wait("the refusal") { self.model.message == "“b.txt” already exists." }
        XCTAssertEqual(try Data(contentsOf: onPhone("/sdcard/Download/sub/b.txt")), Data("sub/b.txt".utf8))
        model.startMoving([sub])
        b.go(sub.path); XCTAssertFalse(model.canMoveHere)
        model.cancelMoving(); XCTAssertNil(model.moving)

        // Another phone has nowhere for them to go.
        model.startMoving([other])
        model.devices.apply([Device(serial: "T", state: .ready, model: "other")], [])
        XCTAssertNil(model.moving)
    }

    /// The list and the grid only hear of drags whose type they asked for, so a dragged phone file has to carry one.
    func testADraggedFileSaysItIsFromThePhone() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = RemoteFile(path: "/sdcard/Download/a.txt", isDirectory: false, size: 1, modified: .now)
        XCTAssertTrue(board.writeObjects([FilePromise.make(RemoteItem(serial: "S", file: file), model: model)]))
        XCTAssertEqual(board.availableType(from: [FilePromise.phoneFile]), FilePromise.phoneFile)
        XCTAssertEqual(board.string(forType: FilePromise.phoneFile), "/sdcard/Download/a.txt")
        XCTAssertTrue(board.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil), "and can still be dropped in Finder")
        XCTAssertTrue(board.fileURLs.isEmpty, "it is not taken for a file on the Mac")
    }

    /// What the list and the grid do with a drag of their own files, as AppKit would ask them.
    func testDroppingOnAFolderInTheSameViewMovesThere() async throws {
        try fill("a.txt", "b.txt", "sub/", "other/")
        let b = model.browser
        b.go("/sdcard/Download")
        try await wait("files") { b.visibleCount == 4 }
        let files = b.sections.flatMap(\.files)
        func named(_ n: String) throws -> RemoteFile { try XCTUnwrap(files.first { $0.name == n }) }
        func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? { view as? V ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first }
        func show(_ mode: BrowserModel.ViewMode) throws -> NSWindow {
            b.viewMode = mode
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: BrowserView(model: model).files)
            window.contentView?.layoutSubtreeIfNeeded()
            return window
        }

        // The list: a.txt onto sub, even at the very edge of its row, and not onto a file or itself.
        var window = try show(.list)
        let table = try XCTUnwrap(find(FileListView.Table.self, in: try XCTUnwrap(window.contentView)))
        let rows = try XCTUnwrap(table.dataSource), actions = try XCTUnwrap(table.actions)
        func row(_ n: String) throws -> Int { try XCTUnwrap((0..<table.numberOfRows).first { (table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue == n }) }
        func at(_ r: Int, edge: CGFloat = 0.5) -> NSPoint { let f = table.rect(ofRow: r); return table.convert(NSPoint(x: f.minX + 80, y: f.minY + f.height * edge), to: nil) }
        actions.dragBegan([try named("a.txt")])
        let drag = FakeDrag(source: table, window: window)
        drag.draggingLocation = at(try row("b.txt"))
        XCTAssertEqual(rows.tableView?(table, validateDrop: drag, proposedRow: try row("b.txt"), proposedDropOperation: .on), [], "a file is nowhere to move to")
        drag.draggingLocation = at(try row("sub"), edge: 0.95)
        XCTAssertEqual(rows.tableView?(table, validateDrop: drag, proposedRow: try row("sub") + 1, proposedDropOperation: .above), .move, "the folder under the pointer counts, whatever gap the table offers")
        XCTAssertEqual(rows.tableView?(table, acceptDrop: drag, row: try row("sub"), dropOperation: .on), true)
        try await wait("the move") { self.names("/sdcard/Download/sub") == ["a.txt"] }
        // A drag from somewhere else with no files of the Mac's is not taken.
        let stranger = FakeDrag(source: NSView(), window: window)
        stranger.draggingLocation = at(try row("sub"))
        XCTAssertEqual(rows.tableView?(table, validateDrop: stranger, proposedRow: try row("sub"), proposedDropOperation: .on), [])
        actions.dragEnded([]); XCTAssertNil(actions.dragging)
        window.close()

        // The grid: b.txt onto other. A folder can't be dropped on itself.
        try await wait("the list") { b.visibleCount == 3 }
        window = try show(.grid)
        let grid = try XCTUnwrap(find(FileGridView.Grid.self, in: try XCTUnwrap(window.contentView)))
        grid.layoutSubtreeIfNeeded()
        func tile(_ n: String) throws -> NSPoint {
            let item = try XCTUnwrap(grid.visibleItems().compactMap { $0 as? Dapplegrim.GridItem }.first { $0.item?.file.name == n }, n)
            return grid.convert(NSPoint(x: item.view.frame.midX, y: item.view.frame.midY), to: nil)
        }
        let other = try named("other"), gridDrag = FakeDrag(source: grid, window: window)
        try XCTUnwrap(grid.coordinator).actions.dragBegan([other])
        gridDrag.draggingLocation = try tile("other")
        XCTAssertEqual(grid.draggingUpdated(gridDrag), [], "onto itself")
        try XCTUnwrap(grid.coordinator).actions.dragBegan([try named("b.txt")])
        gridDrag.draggingLocation = try tile("b.txt")
        XCTAssertEqual(grid.draggingUpdated(gridDrag), [])
        gridDrag.draggingLocation = try tile("other")
        XCTAssertEqual(grid.draggingEntered(gridDrag), .move)
        XCTAssertTrue(grid.prepareForDragOperation(gridDrag)); XCTAssertTrue(grid.performDragOperation(gridDrag))
        try await wait("the move") { self.names("/sdcard/Download/other") == ["b.txt"] }
        XCTAssertEqual(names("/sdcard/Download"), ["other", "sub"]); XCTAssertNil(model.message)
        window.close()
    }

    func testCopyAndPaste() async throws {
        try fill("a.txt", "b.txt", "c.txt")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.clipboard = board
        let b = model.browser
        b.go("/sdcard/Download")
        try await wait("files") { b.visibleCount == 3 }
        XCTAssertFalse(model.canPaste)

        // Copy fetches the files, then puts them on the clipboard together.
        b.selection = ["/sdcard/Download/a.txt", "/sdcard/Download/b.txt"]
        model.copyToClipboard(b.selected)
        try await wait("the copies") { board.fileURLs.count == 2 }
        XCTAssertEqual(board.fileURLs.map(\.lastPathComponent), ["a.txt", "b.txt"])
        XCTAssertEqual(try Data(contentsOf: board.fileURLs[1]), Data("b.txt".utf8))
        XCTAssertTrue(FileManager.default.isWritableFile(atPath: board.fileURLs[0].path), "what is pasted from it must not be read-only")
        XCTAssertEqual(model.transfers.all.map(\.kind), [.copy, .copy]); XCTAssertTrue(b.isSpent)

        // Paste sends files from the clipboard to the open folder, and asks nothing when no name is taken.
        try FileManager.default.createDirectory(at: onPhone("/sdcard/Download/in"), withIntermediateDirectories: true)
        b.go("/sdcard/Download/in")
        XCTAssertTrue(model.canPaste)
        model.paste()
        try await wait("the files") { self.names("/sdcard/Download/in") == ["a.txt", "b.txt"] }

        // A picture on the clipboard, such as a screenshot, becomes a file.
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        board.clearContents(); board.setData(picture.tiffRepresentation, forType: .tiff)
        model.paste()
        try await wait("the picture") { self.names("/sdcard/Download/in").count == 3 }
        let pasted = try XCTUnwrap(names("/sdcard/Download/in").first { $0.hasPrefix("Pasted Image ") && $0.hasSuffix(".png") })
        XCTAssertNotNil(NSImage(contentsOf: onPhone("/sdcard/Download/in/" + pasted)))
        board.clearContents(); XCTAssertFalse(model.canPaste)

        // A folder looks the same from outside when a file in it changes, so it is fetched again each time.
        try fill("album/", "album/x.txt")
        b.go("/sdcard/Download")
        try await wait("files") { b.visibleCount == 5 }
        let album = try XCTUnwrap(b.sections.flatMap(\.files).first { $0.name == "album" })
        model.copyToClipboard([album])
        try await wait("the folder") { board.fileURLs.map(\.lastPathComponent) == ["album"] }
        let first = board.fileURLs[0]
        try Data("changed".utf8).write(to: onPhone("/sdcard/Download/album/x.txt"))
        model.copyToClipboard([album])
        try await wait("the folder again") { board.fileURLs.first.map { $0 != first } ?? false }
        XCTAssertEqual(try Data(contentsOf: board.fileURLs[0].appendingPathComponent("x.txt")), Data("changed".utf8))
    }

    /// A file that was still on its way when the panel closed must not bring it back, and a file being opened is not the panel's to call off.
    func testClosingQuickLookCallsOffOnlyItsOwnFiles() async throws {
        try fill("a.txt", "b.txt", "c.txt")
        let lock = Lock(), phone = FolderPhone(root: folder.appendingPathComponent("phone"), lock: lock)
        model.devices.standIn = { Connection(serial: $0, files: phone, tools: nil) }
        let b = model.browser
        b.go("/sdcard/Download")
        try await wait("files") { b.visibleCount == 3 }
        var shown: [[String]] = [], opened: [Error?] = []
        model.present = { shown.append($0.map(\.lastPathComponent)) }
        model.followPause = .milliseconds(10)
        lock.pullTime = .milliseconds(400)
        let files = b.sections.flatMap(\.files), other = try XCTUnwrap(b.item(files[2])), out = folder.appendingPathComponent("mac/opened.txt")

        model.preview.onVisible(true)
        b.selection = [files[0].path]
        try await wait("the fetch") { self.model.transfers.all.count == 1 }
        model.download(other, to: out, kind: .open) { opened.append($0) }
        // On to another file before the first has arrived, then closed before that one has.
        b.selection = [files[1].path]
        try await wait("the next fetch") { self.model.transfers.all.contains { $0.name == "b.txt" && $0.isActive } }
        XCTAssertFalse(model.transfers.all.contains { $0.name == "a.txt" && $0.isActive })
        model.preview.onVisible(false)
        XCTAssertFalse(model.isPreviewing)
        try await wait("the rest") { opened.count == 1 && self.model.transfers.all.isEmpty }
        XCTAssertNil(opened[0]); XCTAssertEqual(try Data(contentsOf: out), Data("c.txt".utf8))
        XCTAssertEqual(shown, [])
    }

    func testQuickLookFollowsTheSelection() async throws {
        try fill("a.txt", "b.txt", "c.txt", "sub/")
        let b = model.browser
        b.go("/sdcard/Download")
        try await wait("files") { b.visibleCount == 4 }
        var shown: [[String]] = []
        model.present = { shown.append($0.map(\.lastPathComponent)) }
        model.followPause = .milliseconds(10)

        // Not while the panel is closed.
        b.selection = ["/sdcard/Download/a.txt"]
        try await Task.sleep(for: .milliseconds(150)); XCTAssertEqual(shown, [])

        model.preview.onVisible(true)
        b.selection = ["/sdcard/Download/b.txt"]
        try await wait("b") { shown == [["b.txt"]] }
        // Passing over files on the way to another only fetches where it stops.
        b.selection = ["/sdcard/Download/a.txt"]; b.selection = ["/sdcard/Download/c.txt"]
        try await wait("c") { shown == [["b.txt"], ["c.txt"]] }
        // A folder, or several files, leave the panel as it is.
        b.selection = ["/sdcard/Download/sub"]; try await Task.sleep(for: .milliseconds(150))
        b.selection = ["/sdcard/Download/a.txt", "/sdcard/Download/b.txt"]; try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(shown, [["b.txt"], ["c.txt"]])
        XCTAssertTrue(model.transfers.all.isEmpty, "opened files leave no record")
    }

    func testNoScreenshot() async throws {
        model.takeScreenshot()
        XCTAssertTrue(model.transfers.all.isEmpty)
        model.saveScreenshot(in: folder, reveal: false)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["mac", "phone"])
    }
}

private final class Lock: @unchecked Sendable { var isLocked = false; var pullTime = Duration.zero }

private struct FolderPhone: PhoneFiles {
    let root: URL
    var lock = Lock()
    private func check() throws { if lock.isLocked { throw ADBError.locked } }
    private func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    func list(_ dir: String) async throws -> [RemoteFile] {
        try check()
        return try FileManager.default.contentsOfDirectory(atPath: url(dir).path).map { name in
            let path = Parse.join(dir, name), a = try FileManager.default.attributesOfItem(atPath: url(path).path)
            return RemoteFile(path: path, isDirectory: a[.type] as? FileAttributeType == .typeDirectory,
                              size: (a[.size] as? NSNumber)?.int64Value ?? 0, modified: a[.modificationDate] as? Date ?? .distantPast)
        }
    }
    func makeDirectory(in dir: String, name: String) async throws {
        try FileManager.default.createDirectory(at: url(Parse.join(dir, name)), withIntermediateDirectories: false)
    }
    func rename(_ file: RemoteFile, to name: String) async throws {
        try FileManager.default.moveItem(at: url(file.path), to: url(file.path).deletingLastPathComponent().appendingPathComponent(name))
    }
    func move(_ files: [RemoteFile], to dir: String) async throws {
        try check()
        for f in files where try f.needsMove(to: dir) {
            let to = url(Parse.join(dir, f.name))
            guard !FileManager.default.fileExists(atPath: to.path) else { throw ADBError.alreadyExists(f.name) }
            try FileManager.default.moveItem(at: url(f.path), to: to)
        }
    }
    func delete(_ files: [RemoteFile]) async throws { for f in files { try FileManager.default.removeItem(at: url(f.path)) } }
    func push(_ local: URL, toDirectory dir: String, name: String, replace: Bool, id: UUID, progress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.copyItem(at: local, to: url(Parse.join(dir, name)))
    }
    func pull(_ remote: String, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await Task.sleep(for: lock.pullTime)
        try FileManager.default.copyItem(at: url(remote), to: destination)
    }
    func recover(_ uploads: [UnfinishedUpload]) async throws {}
    func existing(_ dirs: [String]) async throws -> [String] { try check(); return dirs.filter { FileManager.default.fileExists(atPath: url($0).path) } }
    func removableVolumes() async throws -> [String] { try check(); return [] }
    func recentFiles() async throws -> [RemoteFile] { [] }
    func mediaIDs(directory: String) async throws -> [String: Int] { [:] }
    func thumbnail(_ file: RemoteFile, maxPixel: Int, mediaID: @Sendable () async -> Int?) async throws -> Thumbnail? { nil }
}

/// A drag as AppKit describes it to the view under the pointer.
private final class FakeDrag: NSObject, NSDraggingInfo {
    let source: NSView, window: NSWindow
    let board = NSPasteboard.withUniqueName()
    init(source: NSView, window: NSWindow) { self.source = source; self.window = window; super.init() }
    deinit { board.releaseGlobally() }
    var draggingLocation = NSPoint.zero
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
