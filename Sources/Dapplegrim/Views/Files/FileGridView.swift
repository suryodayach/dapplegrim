import AppKit
import DapplegrimCore
import SwiftUI

/// The icon view. It only creates and loads what is on screen, so large camera
/// folders stay quick.
struct FileGridView: NSViewRepresentable {
    let model: AppModel
    let sections: [FileSection]
    let selection: Set<String>
    let isSpent: Bool
    let iconSize: Double
    let refreshCount: Int

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator, v = Grid()
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 12
        layout.sectionInset = NSEdgeInsets(top: 12, left: 16, bottom: 16, right: 16)
        layout.sectionHeadersPinToVisibleBounds = true
        v.collectionViewLayout = layout
        v.register(GridItem.self, forItemWithIdentifier: GridItem.id)
        v.register(GridHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: GridHeader.id)
        v.isSelectable = true
        v.allowsMultipleSelection = true
        v.backgroundColors = [Brand.paper]
        v.dataSource = c; v.delegate = c
        v.coordinator = c
        v.registerForDraggedTypes([.fileURL, FilePromise.phoneFile])
        v.setDraggingSourceOperationMask(.copy, forLocal: false)
        v.setDraggingSourceOperationMask(.move, forLocal: true)
        v.setAccessibilityLabel("Phone files")
        let menu = NSMenu(); menu.delegate = c.actions; v.menu = menu
        c.grid = v
        let s = NSScrollView(); s.documentView = v; s.hasVerticalScroller = true
        s.automaticallyAdjustsContentInsets = false; s.contentInsets.bottom = SelectionBar.room
        s.drawsBackground = true; s.backgroundColor = Brand.paper
        return s
    }

    func updateNSView(_ v: NSScrollView, context: Context) { context.coordinator.update(sections, selection, isSpent, iconSize, refreshCount) }

    final class Grid: NSCollectionView, NSUserInterfaceValidations {
        weak var coordinator: Coordinator?
        private(set) var menuPath: IndexPath?
        private weak var dropTarget: GridItem?

        private func indexPath(_ windowPoint: NSPoint) -> IndexPath? { indexPathForItem(at: convert(windowPoint, from: nil)) }

        override func keyDown(with e: NSEvent) { if coordinator?.actions.key(e) != true { super.keyDown(with: e) } }
        @objc func copy(_ sender: Any?) { coordinator?.actions.copy() }
        @objc func paste(_ sender: Any?) { coordinator?.actions.paste() }
        func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool { coordinator?.actions.validate(item.action) ?? true }
        override func mouseDown(with e: NSEvent) {
            let p = indexPath(e.locationInWindow)
            if coordinator?.actions.clickedSelected(p.flatMap { coordinator?.file($0) }, e, in: self) == true { return }
            super.mouseDown(with: e)
            if e.clickCount == 2, let p = indexPath(e.locationInWindow) { coordinator?.open(p) }
        }
        override func magnify(with e: NSEvent) { coordinator.map { $0.model.browser.resizeIcons(by: $0.model.browser.iconSize * e.magnification) } }
        override func menu(for e: NSEvent) -> NSMenu? { menuPath = indexPath(e.locationInWindow); return super.menu(for: e) }

        // Drops are handled here because the delegate is never asked when the grid is empty.
        /// Files dragged from this very grid can only go into one of its folders.
        private func isOwn(_ s: NSDraggingInfo) -> Bool { s.draggingSource as? NSCollectionView === self }
        private func target(_ s: NSDraggingInfo) {
            var item: GridItem?
            if let p = indexPath(s.draggingLocation), let f = coordinator?.file(p), f.isDirectory, !isOwn(s) || coordinator?.actions.canMove(to: f) == true { item = self.item(at: p) as? GridItem }
            if item !== dropTarget { dropTarget?.isDropTarget = false; item?.isDropTarget = true; dropTarget = item }
            coordinator?.actions.hover(s, over: item?.item?.file)
        }
        override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
        override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
            target(s)
            if isOwn(s) { return dropTarget == nil ? [] : .move }
            return s.draggingPasteboard.fileURLs.isEmpty ? [] : .copy
        }
        override func draggingExited(_ s: NSDraggingInfo?) { dropTarget?.isDropTarget = false; dropTarget = nil; coordinator?.actions.hover(nil) }
        override func draggingEnded(_ s: NSDraggingInfo) { draggingExited(s) }
        override func prepareForDragOperation(_ s: NSDraggingInfo) -> Bool { true }
        override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
            let folder = dropTarget?.item?.file
            draggingExited(s)
            if isOwn(s) { return coordinator?.actions.moveDragged(to: folder) ?? false }
            return coordinator?.actions.drop(s, on: folder) ?? false
        }
        override func concludeDragOperation(_ s: NSDraggingInfo?) {}
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
        let model: AppModel
        let actions: FileActions
        weak var grid: Grid?
        private var sections: [FileSection] = []
        private var iconSize = 0.0
        private var refreshCount = 0
        private var isSpent = false

        init(_ m: AppModel) {
            model = m
            actions = FileActions(m)
            super.init()
            actions.targets = { [weak self] in self?.clicked ?? [] }
        }

        func file(_ p: IndexPath) -> RemoteFile? {
            sections.indices.contains(p.section) && sections[p.section].files.indices.contains(p.item) ? sections[p.section].files[p.item] : nil
        }
        func open(_ p: IndexPath) { if let f = file(p) { model.openFromClick(f) } }

        private var clicked: [RemoteFile] {
            guard let grid, let p = grid.menuPath, let f = file(p) else { return [] }
            if grid.selectionIndexPaths.contains(p) { return model.browser.selected }
            model.browser.selection = [f.path]
            return [f]
        }

        func update(_ new: [FileSection], _ selection: Set<String>, _ spent: Bool, _ size: Double, _ refresh: Int) {
            guard let grid, let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
            if size != iconSize {
                iconSize = size
                layout.itemSize = NSSize(width: size, height: size + 40)
            }
            if new != sections || refresh != refreshCount { sections = new; refreshCount = refresh; grid.reloadData() }
            var wanted: Set<IndexPath> = []
            if !selection.isEmpty {
                for (s, section) in sections.enumerated() {
                    for (i, f) in section.files.enumerated() where selection.contains(f.path) { wanted.insert(IndexPath(item: i, section: s)) }
                }
            }
            if wanted != grid.selectionIndexPaths { grid.selectionIndexPaths = wanted }
            if spent != isSpent {
                isSpent = spent
                for case let i as GridItem in grid.visibleItems() { i.isSpent = spent }
            }
        }

        func numberOfSections(in v: NSCollectionView) -> Int { sections.count }
        func collectionView(_ v: NSCollectionView, numberOfItemsInSection s: Int) -> Int { sections[s].files.count }

        func collectionView(_ v: NSCollectionView, itemForRepresentedObjectAt p: IndexPath) -> NSCollectionViewItem {
            let cell = v.makeItem(withIdentifier: GridItem.id, for: p) as! GridItem
            if let f = file(p), let item = model.browser.item(f) { cell.show(item, model.thumbnails) }
            cell.isSpent = isSpent
            return cell
        }

        func collectionView(_ v: NSCollectionView, viewForSupplementaryElementOfKind kind: String, at p: IndexPath) -> NSView {
            let h = v.makeSupplementaryView(ofKind: kind, withIdentifier: GridHeader.id, for: p) as! GridHeader
            let s = sections[p.section]
            h.label.stringValue = "\(s.title ?? "")  \(s.files.count)"
            return h
        }

        func collectionView(_ v: NSCollectionView, layout: NSCollectionViewLayout, referenceSizeForHeaderInSection s: Int) -> NSSize {
            sections[s].title == nil ? .zero : NSSize(width: 0, height: 28)
        }

        private func syncSelection() {
            guard let grid else { return }
            model.browser.selection = Set(grid.selectionIndexPaths.compactMap { file($0)?.path })
        }
        func collectionView(_ v: NSCollectionView, didSelectItemsAt p: Set<IndexPath>) { syncSelection() }
        func collectionView(_ v: NSCollectionView, didDeselectItemsAt p: Set<IndexPath>) { syncSelection() }

        func collectionView(_ v: NSCollectionView, draggingSession s: NSDraggingSession, endedAt p: NSPoint, dragOperation op: NSDragOperation) { actions.dragEnded(op) }
        func collectionView(_ v: NSCollectionView, canDragItemsAt p: Set<IndexPath>, with e: NSEvent) -> Bool { true }
        func collectionView(_ v: NSCollectionView, draggingSession s: NSDraggingSession, willBeginAt point: NSPoint, forItemsAt p: Set<IndexPath>) { actions.dragBegan(p.sorted().compactMap(file)) }
        func collectionView(_ v: NSCollectionView, pasteboardWriterForItemAt p: IndexPath) -> NSPasteboardWriting? { file(p).flatMap(actions.promise) }
    }
}

final class GridHeader: NSView {
    static let id = NSUserInterfaceItemIdentifier("GridHeader")
    let label = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = Brand.font(14, .bold)
        label.textColor = Brand.heading
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), label.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirty: NSRect) { Brand.paper.setFill(); bounds.fill() }
}

final class GridItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("GridItem")
    private(set) var item: RemoteItem?
    private var loading: Task<Void, Never>?
    private let tile = NSView()
    private let picture = NSView()
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let play = NSImageView(image: NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "Video")!)
    private let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)!)

    override var isSelected: Bool { didSet { style() } }
    var isDropTarget = false { didSet { style() } }
    var isSpent = false { didSet { if isSpent != oldValue { style() } } }

    override func loadView() {
        view = NSView()
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 14
        tile.layer?.borderWidth = 0
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 10
        picture.layer?.masksToBounds = true
        picture.layer?.contentsGravity = .resizeAspectFill
        icon.imageScaling = .scaleProportionallyUpOrDown
        play.symbolConfiguration = .init(pointSize: 26, weight: .regular).applying(.init(paletteColors: [.white, .black.withAlphaComponent(0.45)]))
        name.alignment = .center
        name.font = .systemFont(ofSize: 12)
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byCharWrapping
        name.cell?.truncatesLastVisibleLine = true
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [tile, name] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        check.symbolConfiguration = .init(pointSize: 20, weight: .bold).applying(.init(paletteColors: [Brand.ink, Brand.orange]))
        check.isHidden = true
        for v in [picture, icon, play, check] { v.translatesAutoresizingMaskIntoConstraints = false; tile.addSubview(v) }
        NSLayoutConstraint.activate([
            tile.topAnchor.constraint(equalTo: view.topAnchor), tile.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tile.trailingAnchor.constraint(equalTo: view.trailingAnchor), tile.heightAnchor.constraint(equalTo: tile.widthAnchor),
            picture.topAnchor.constraint(equalTo: tile.topAnchor, constant: 4), picture.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -4),
            picture.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 4), picture.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -4),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor), icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            icon.widthAnchor.constraint(equalTo: tile.widthAnchor, multiplier: 0.62), icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            play.centerXAnchor.constraint(equalTo: tile.centerXAnchor), play.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            check.topAnchor.constraint(equalTo: tile.topAnchor, constant: 9), check.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -9),
            name.topAnchor.constraint(equalTo: tile.bottomAnchor, constant: 3), name.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
            name.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -2),
        ])
    }

    func show(_ item: RemoteItem, _ loader: ThumbnailLoader) {
        self.item = item
        name.stringValue = item.file.name
        view.toolTip = item.file.isDirectory ? item.file.name : "\(item.file.name)\n\(item.file.size.formatted(.byteCount(style: .file)))\n\(item.file.modified.formatted(date: .abbreviated, time: .shortened))"
        view.setAccessibilityLabel(item.file.name)
        icon.image = Icon.image(item.file)
        set(loader.cached(item))
        guard picture.isHidden else { return }
        loading = Task { [weak self] in
            let image = await loader.load(item)
            // The cell may be showing another file by now.
            guard !Task.isCancelled, let self, self.item == item else { return }
            self.set(image)
        }
    }

    private func set(_ image: NSImage?) {
        picture.layer?.contents = image
        picture.isHidden = image == nil
        icon.isHidden = image != nil
        play.isHidden = image == nil || item?.file.kind != .video
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel(); loading = nil
        item = nil; isDropTarget = false
        set(nil)
    }

    private func style() {
        let on = isSelected && !isSpent || isDropTarget, faint = isSelected && !on
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            tile.layer?.backgroundColor = on ? Brand.orange.withAlphaComponent(0.16).cgColor : nil
            tile.layer?.borderColor = Brand.orange.withAlphaComponent(faint ? 0.45 : 1).cgColor
            tile.layer?.borderWidth = on ? 3 : faint ? 1.5 : 0
        }
        check.isHidden = !isSelected || isSpent
        name.font = .systemFont(ofSize: 12, weight: on ? .semibold : .regular)
    }
}
