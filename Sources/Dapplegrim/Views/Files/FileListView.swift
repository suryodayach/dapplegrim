import AppKit
import DapplegrimCore
import SwiftUI

/// AppKit's table, because SwiftUI's cannot drag out promised files reliably.
struct FileListView: NSViewRepresentable {
    let model: AppModel
    let sections: [FileSection]
    let selection: Set<String>
    let isSpent: Bool
    let arrangement: Arrangement

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator, t = Table()
        for (sort, title, width) in [(Arrangement.Sort.name, "Name", 220.0), (.date, "Modified", 170.0), (.size, "Size", 80.0), (.kind, "Kind", 90.0)] {
            let col = NSTableColumn(identifier: .init(sort.rawValue))
            col.headerCell = HeaderCell(textCell: title)
            col.title = title; col.width = width; col.minWidth = 60
            col.sortDescriptorPrototype = NSSortDescriptor(key: sort.rawValue, ascending: sort == .name || sort == .kind)
            t.addTableColumn(col)
        }
        t.headerView = Header(frame: NSRect(x: 0, y: 0, width: 0, height: 30))
        t.cornerView = nil
        t.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        t.allowsMultipleSelection = true
        t.backgroundColor = Brand.paper
        t.intercellSpacing = NSSize(width: 6, height: 2)
        t.floatsGroupRows = true
        t.rowHeight = 38
        t.style = .fullWidth
        t.dataSource = c; t.delegate = c
        t.target = c; t.doubleAction = #selector(Coordinator.openRow)
        t.registerForDraggedTypes([.fileURL, FilePromise.phoneFile])
        t.setDraggingSourceOperationMask(.copy, forLocal: false)
        t.setDraggingSourceOperationMask(.move, forLocal: true)
        t.setAccessibilityLabel("Phone files")
        let menu = NSMenu(); menu.delegate = c.actions; t.menu = menu
        t.actions = c.actions
        c.table = t
        let s = NSScrollView(); s.documentView = t; s.hasVerticalScroller = true
        s.automaticallyAdjustsContentInsets = false; s.contentInsets.bottom = SelectionBar.room
        s.drawsBackground = true; s.backgroundColor = Brand.paper
        return s
    }

    func updateNSView(_ v: NSScrollView, context: Context) { context.coordinator.update(sections, selection, isSpent, arrangement) }

    final class Table: NSTableView {
        weak var actions: FileActions?
        override func draggingExited(_ s: NSDraggingInfo?) { super.draggingExited(s); actions?.hover(nil) }
        override func draggingEnded(_ s: NSDraggingInfo) { super.draggingEnded(s); actions?.hover(nil) }
        override func mouseDown(with e: NSEvent) {
            let r = row(at: convert(e.locationInWindow, from: nil))
            if actions?.clickedSelected((delegate as? Coordinator)?.file(r), e, in: self) != true { super.mouseDown(with: e) }
        }
        override func keyDown(with e: NSEvent) { if actions?.key(e) != true { super.keyDown(with: e) } }
        @objc func copy(_ sender: Any?) { actions?.copy() }
        @objc func paste(_ sender: Any?) { actions?.paste() }
        override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool { actions?.validate(item.action) ?? super.validateUserInterfaceItem(item) }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private enum Row {
            case header(String), file(RemoteFile)
            var file: RemoteFile? { if case .file(let f) = self { f } else { nil } }
        }
        let model: AppModel
        let actions: FileActions
        weak var table: Table?
        private var sections: [FileSection] = []
        private var rows: [Row] = []
        private var updating = false
        private var isSpent = false

        init(_ m: AppModel) {
            model = m
            actions = FileActions(m)
            super.init()
            actions.targets = { [weak self] in self?.clicked ?? [] }
        }

        func update(_ new: [FileSection], _ selection: Set<String>, _ spent: Bool, _ a: Arrangement) {
            guard let table else { return }
            updating = true
            defer { updating = false }
            if table.sortDescriptors.first?.key != a.sort.rawValue || table.sortDescriptors.first?.ascending != a.ascending {
                table.sortDescriptors = [NSSortDescriptor(key: a.sort.rawValue, ascending: a.ascending)]
            }
            if new != sections {
                sections = new
                rows = new.flatMap { s in (s.title.map { [Row.header("\($0)  \(s.files.count)")] } ?? []) + s.files.map(Row.file) }
                table.reloadData()
            }
            let wanted = IndexSet(rows.indices.filter { rows[$0].file.map { selection.contains($0.path) } ?? false })
            if wanted != table.selectedRowIndexes { table.selectRowIndexes(wanted, byExtendingSelection: false) }
            if spent != isSpent {
                isSpent = spent
                table.enumerateAvailableRowViews { v, _ in (v as? BrandRow)?.isSpent = spent }
            }
        }

        fileprivate func file(_ row: Int) -> RemoteFile? { rows.indices.contains(row) ? rows[row].file : nil }

        private var clicked: [RemoteFile] {
            guard let table, let f = file(table.clickedRow) else { return [] }
            if table.selectedRowIndexes.contains(table.clickedRow) { return table.selectedRowIndexes.compactMap(file) }
            model.browser.selection = [f.path]
            return [f]
        }

        func numberOfRows(in t: NSTableView) -> Int { rows.count }
        func tableView(_ t: NSTableView, heightOfRow row: Int) -> CGFloat { file(row) == nil ? 30 : 38 }
        func tableView(_ t: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { file(row) == nil ? PlainRow() : BrandRow(isSpent) }
        func tableView(_ t: NSTableView, isGroupRow row: Int) -> Bool { file(row) == nil }
        func tableView(_ t: NSTableView, shouldSelectRow row: Int) -> Bool { file(row) != nil }

        func tableView(_ t: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
            guard !updating, let d = t.sortDescriptors.first, let sort = d.key.flatMap(Arrangement.Sort.init) else { return }
            model.browser.arrangement.sort = sort
            model.browser.arrangement.ascending = d.ascending
        }

        func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
            guard case .file(let f) = rows[row] else {
                guard case .header(let title) = rows[row] else { return nil }
                let cell = makeCell(.init("header"), in: t, icon: false)
                cell.textField?.stringValue = title
                cell.textField?.font = Brand.font(13, .bold)
                cell.textField?.textColor = Brand.heading
                return cell
            }
            guard let col, let sort = Arrangement.Sort(rawValue: col.identifier.rawValue) else { return nil }
            let cell = makeCell(col.identifier, in: t, icon: sort == .name)
            switch sort {
            case .name: cell.textField?.stringValue = f.name; (cell as? NameCell)?.show(f, model)
            case .size: cell.textField?.stringValue = f.isDirectory ? "—" : f.size.formatted(.byteCount(style: .file))
            case .date: cell.textField?.stringValue = f.modified.formatted(date: .abbreviated, time: .shortened)
            case .kind: cell.textField?.stringValue = f.kind.itemTitle
            }
            return cell
        }

        private func makeCell(_ id: NSUserInterfaceItemIdentifier, in t: NSTableView, icon: Bool) -> NSTableCellView {
            if let old = t.makeView(withIdentifier: id, owner: nil) as? NSTableCellView { return old }
            let cell = icon ? NameCell() : NSTableCellView(), text = NSTextField(labelWithString: "")
            cell.identifier = id
            text.lineBreakMode = .byTruncatingMiddle
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text); cell.textField = text
            var lead = cell.leadingAnchor
            if icon {
                let image = NSImageView()
                image.imageScaling = .scaleProportionallyUpOrDown
                image.wantsLayer = true; image.layer?.cornerRadius = 6; image.layer?.masksToBounds = true
                text.font = .systemFont(ofSize: 13, weight: .medium)
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image); cell.imageView = image
                NSLayoutConstraint.activate([image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                                             image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                                             image.widthAnchor.constraint(equalToConstant: 30), image.heightAnchor.constraint(equalToConstant: 30)])
                lead = image.trailingAnchor
            } else { text.textColor = .secondaryLabelColor }
            NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: lead, constant: icon ? 10 : 6),
                                         text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                                         text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }

        func tableViewSelectionDidChange(_ n: Notification) {
            guard !updating, let table else { return }
            model.browser.selection = Set(table.selectedRowIndexes.compactMap { file($0)?.path })
        }

        func tableView(_ t: NSTableView, draggingSession s: NSDraggingSession, endedAt p: NSPoint, operation op: NSDragOperation) { actions.dragEnded(op) }

        @objc func openRow() { if let t = table, let f = file(t.clickedRow) { model.openFromClick(f) } }

        func tableView(_ t: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? { file(row).flatMap(actions.promise) }

        func tableView(_ t: NSTableView, draggingSession s: NSDraggingSession, willBeginAt p: NSPoint, forRowIndexes rows: IndexSet) { actions.dragBegan(rows.compactMap(file)) }

        /// Files dragged from this very list can only go into one of its folders.
        private func isOwn(_ info: NSDraggingInfo) -> Bool { info.draggingSource as? NSTableView === table }
        /// The folder under the pointer. The table would rather offer the gap between two rows when the pointer is near an edge.
        private func folder(under info: NSDraggingInfo, in t: NSTableView) -> (row: Int, file: RemoteFile)? {
            let row = t.row(at: t.convert(info.draggingLocation, from: nil))
            return file(row).flatMap { $0.isDirectory ? (row, $0) : nil }
        }

        func tableView(_ t: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
            if isOwn(info) {
                guard let target = folder(under: info, in: t), actions.canMove(to: target.file) else { return [] }
                t.setDropRow(target.row, dropOperation: .on)
                return .move
            }
            guard !info.draggingPasteboard.fileURLs.isEmpty else { return [] }
            if !(op == .on && file(row)?.isDirectory == true) { t.setDropRow(-1, dropOperation: .on) }
            actions.hover(info, over: op == .on ? file(row).flatMap { $0.isDirectory ? $0 : nil } : nil)
            return .copy
        }

        func tableView(_ t: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation op: NSTableView.DropOperation) -> Bool {
            if isOwn(info) { return actions.moveDragged(to: folder(under: info, in: t)?.file) }
            return actions.drop(info, on: file(row).flatMap { $0.isDirectory ? $0 : nil })
        }
    }
}

/// The column names, on the same background as the files.
private final class Header: NSTableHeaderView {
    override func draw(_ dirty: NSRect) {
        Brand.paper.setFill(); bounds.fill()
        guard let table = tableView else { return }
        for (i, column) in table.tableColumns.enumerated() { column.headerCell.draw(withFrame: headerRect(ofColumn: i), in: self) }
    }
}

private final class HeaderCell: NSTableHeaderCell {
    override func draw(withFrame r: NSRect, in view: NSView) {
        guard let table = (view as? NSTableHeaderView)?.tableView else { return }
        let sorted = table.sortDescriptors.first, isSorted = table.tableColumns.first { $0.headerCell === self }?.sortDescriptorPrototype?.key == sorted?.key
        let text = NSAttributedString(string: stringValue + (isSorted ? (sorted?.ascending == true ? "  ↑" : "  ↓") : ""),
                                      attributes: [.font: Brand.font(12, .semibold), .foregroundColor: isSorted ? Brand.heading : .secondaryLabelColor])
        text.draw(at: NSPoint(x: r.minX + 9, y: r.midY - text.size().height / 2))
    }
    override func highlight(_ on: Bool, withFrame r: NSRect, in view: NSView) { draw(withFrame: r, in: view) }
    override func drawSortIndicator(withFrame r: NSRect, in view: NSView, ascending: Bool, priority: Int) {}
}

/// A group's title.
private final class PlainRow: NSTableRowView {
    override func drawBackground(in dirty: NSRect) { Brand.paper.setFill(); bounds.fill() }
    override func drawSeparator(in dirty: NSRect) {}
}

/// Selected rows are orange, like everything else that is picked in Dapplegrim.
private final class BrandRow: NSTableRowView {
    var isSpent: Bool { didSet { if isSpent != oldValue { needsDisplay = true } } }
    init(_ spent: Bool) { isSpent = spent; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override func drawSelection(in dirty: NSRect) {
        if isSpent {
            Brand.orange.withAlphaComponent(0.45).setStroke()
            let line = NSBezierPath(roundedRect: bounds.insetBy(dx: 6.75, dy: 1.75), xRadius: 8, yRadius: 8)
            line.lineWidth = 1.5; line.stroke(); return
        }
        Brand.orange.withAlphaComponent(isEmphasized ? 0.3 : 0.18).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 8, yRadius: 8).fill()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// A file's name beside its picture, or its icon until that arrives.
private final class NameCell: NSTableCellView {
    private var loading: Task<Void, Never>?

    @MainActor func show(_ f: RemoteFile, _ model: AppModel) {
        loading?.cancel()
        imageView?.image = Icon.image(f)
        guard f.kind == .image || f.kind == .video, let item = model.browser.item(f) else { return }
        if let known = model.thumbnails.cached(item) { imageView?.image = Self.square(known); return }
        loading = Task { [weak self] in
            guard let picture = await model.thumbnails.load(item), !Task.isCancelled else { return }
            self?.imageView?.image = Self.square(picture)
        }
    }
    override func prepareForReuse() { super.prepareForReuse(); loading?.cancel(); loading = nil }

    private static func square(_ i: NSImage) -> NSImage {
        let side = min(i.size.width, i.size.height)
        guard side > 0 else { return i }
        return NSImage(size: NSSize(width: 60, height: 60), flipped: false) { r in
            i.draw(in: r, from: NSRect(x: (i.size.width - side) / 2, y: (i.size.height - side) / 2, width: side, height: side), operation: .copy, fraction: 1); return true
        }
    }
}

extension FileKind {
    var itemTitle: String {
        switch self {
        case .folder: "Folder"
        case .image: "Image"
        case .video: "Video"
        case .audio: "Audio"
        case .document: "Document"
        case .app: "App"
        case .archive: "Archive"
        case .other: "File"
        }
    }
}
