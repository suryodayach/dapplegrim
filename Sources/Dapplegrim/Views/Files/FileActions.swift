import AppKit
import DapplegrimCore

/// The right-click menu, keys and drops shared by the list and the grid.
@MainActor
final class FileActions: NSObject, NSMenuDelegate {
    let model: AppModel
    var targets: () -> [RemoteFile] = { [] }
    init(_ m: AppModel) { model = m }

    func key(_ e: NSEvent) -> Bool {
        let cmd = e.modifierFlags.contains(.command), selected = model.browser.selected
        switch (e.keyCode, cmd) {
        case (36, false), (125, true): if selected.count == 1 { model.openFromClick(selected[0]) }; return true
        case (49, false): model.togglePreview(); return true
        default: return false
        }
    }

    /// Returns first, so Finder is not stuck waiting behind a dialog.
    func drop(_ info: NSDraggingInfo, on folder: RemoteFile?) -> Bool {
        let urls = info.draggingPasteboard.fileURLs, dir = folder?.path ?? model.browser.path
        hover(nil)
        guard !urls.isEmpty else { return false }
        DispatchQueue.main.async { self.model.upload(urls, to: dir) }
        return true
    }

    /// Shows where files being dragged would go. A nil drag means they left again.
    func hover(_ info: NSDraggingInfo?, over folder: RemoteFile? = nil) {
        let count = info?.draggingPasteboard.fileURLs.count ?? 0
        let drop = count == 0 ? nil : AppModel.Drop(count: count, folder: folder?.name ?? model.browser.title)
        if model.drop != drop { model.drop = drop }
    }

    /// AppKit asks for every dragged file in one go, so those belong together.
    private var dragTrip: Trip?
    func promise(_ f: RemoteFile) -> NSPasteboardWriting? {
        guard let item = model.browser.item(f) else { return nil }
        if dragTrip == nil { dragTrip = Trip(); DispatchQueue.main.async { self.dragTrip = nil } }
        return FilePromise.make(item, model: model, trip: dragTrip!)
    }
    func dragEnded(_ operation: NSDragOperation) { if !operation.isEmpty { model.spend(model.browser.selected) }; dragging = nil }

    /// The files of a drag that started in this view, and the phone they are on. Dropped on one of the folders
    /// beside them, they move there. Not if another phone has taken its place since: it may have files of the same name.
    private(set) var dragging: (serial: String, files: [RemoteFile])?
    func dragBegan(_ files: [RemoteFile]) { dragging = model.devices.connection.map { ($0.serial, files) } }
    func canMove(to folder: RemoteFile?) -> Bool {
        guard let folder, let dragging, folder.isDirectory, dragging.serial == model.devices.connection?.serial else { return false }
        return model.canMove(dragging.files, to: folder.path)
    }
    func moveDragged(to folder: RemoteFile?) -> Bool {
        guard let folder, let dragging, canMove(to: folder) else { return false }
        DispatchQueue.main.async { self.model.move(dragging.files, to: folder.path, on: dragging.serial) }
        return true
    }

    // MARK: Copy and paste

    /// Whether Edit → Copy or Paste has something to do here. Nil for any other command.
    func validate(_ action: Selector?) -> Bool? {
        switch action {
        case #selector(NSText.copy(_:)): !model.browser.selection.isEmpty && !model.browser.isSpent
        case #selector(NSText.paste(_:)): model.canPaste
        default: nil
        }
    }
    func copy() { model.copyToClipboard(model.browser.selected) }
    func paste() { model.paste() }

    /// A click on one of the faintly marked files picks the whole group again, and the next picks only that file.
    /// Returns false for any other click, and for drags.
    func clickedSelected(_ f: RemoteFile?, _ e: NSEvent, in view: NSView) -> Bool {
        let b = model.browser
        let wasSpent = b.isSpent
        guard wasSpent || b.selection.count > 1, let f, b.selection.contains(f.path), e.clickCount == 1, e.modifierFlags.isDisjoint(with: [.command, .shift, .control]), let window = view.window else { return false }
        b.isSpent = false
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                if !wasSpent { b.selection = [f.path] }
                window.makeFirstResponder(view)
                return true
            }
            if hypot(next.locationInWindow.x - e.locationInWindow.x, next.locationInWindow.y - e.locationInWindow.y) > 3 {
                // It is a drag after all, which AppKit handles from here.
                window.postEvent(next, atStart: true); return false
            }
        }
        return false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let files = targets()
        if !files.isEmpty { model.browser.isSpent = false }
        let model = model, phone = model.devices.connection
        func add(_ title: String, _ run: @escaping () -> Void) {
            let i = NSMenuItem(title: title, action: #selector(runItem(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = {
                // The phone may have been swapped while the menu was open.
                if let phone, model.isCurrent(phone) { run() }
            }
            menu.addItem(i)
        }
        if files.isEmpty {
            add("New Folder…") { model.newFolder() }
            if model.canPaste { add("Paste") { model.paste() } }
            add("Refresh") { model.refresh() }
            return
        }
        if files.count == 1 { add("Open") { model.open(files[0]) } }
        if files.contains(where: { !$0.isDirectory }) { add("Quick Look") { model.togglePreview() } }
        add("Save to Mac Downloads") { model.saveToDownloads(files) }
        add("Save to…") { model.chooseAndSave(files) }
        add("Copy") { model.copyToClipboard(files) }
        menu.addItem(.separator())
        if files.count == 1 { add("Rename…") { model.rename(files[0]) } }
        add("Move…") { model.startMoving(files) }
        add("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(files.map(\.path).joined(separator: "\n"), forType: .string)
        }
        menu.addItem(.separator())
        add("Delete…") { model.delete(files) }
    }

    @objc private func runItem(_ i: NSMenuItem) { (i.representedObject as? () -> Void)?() }
}

extension NSPasteboard {
    var fileURLs: [URL] {
        readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}
