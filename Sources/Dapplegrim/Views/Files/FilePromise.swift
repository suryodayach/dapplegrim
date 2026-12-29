import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A phone file being dragged. It is only copied once something accepts the drop.
final class FilePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    private var item: RemoteItem!
    private weak var model: AppModel?
    private var trip: Trip!
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    @MainActor static func make(_ item: RemoteItem, model: AppModel, trip given: Trip? = nil) -> FilePromise {
        let p = FilePromise(), trip = given ?? Trip()
        p.item = item
        p.model = model
        p.trip = trip
        trip.planned.append(item.file.isDirectory ? 0 : item.file.size)
        let byName = UTType(filenameExtension: (item.file.name as NSString).pathExtension)
        p.fileType = (item.file.isDirectory ? .folder : byName.flatMap { $0.conforms(to: .data) ? $0 : nil } ?? .data).identifier
        p.delegate = p
        return p
    }

    /// Marks a drag as one of phone files. A promise alone has no type the list and the grid take drops of,
    /// and they need to see it to let files be dropped on a folder beside them.
    static let phoneFile = NSPasteboard.PasteboardType("org.dapplegrim.phone-file")
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] { super.writableTypes(for: pasteboard) + [Self.phoneFile] }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == Self.phoneFile ? item.file.path : super.pasteboardPropertyList(forType: type)
    }

    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType fileType: String) -> String { item.file.name }
    func operationQueue(for p: NSFilePromiseProvider) -> OperationQueue { Self.queue }
    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        let item = self.item!, trip = self.trip!
        // Retrying a failed copy finishes it again, but Finder expects a single answer.
        var answer: ((Error?) -> Void)? = completionHandler
        Task { @MainActor [weak model] in
            guard let model else { answer?(CancellationError()); return }
            model.download(item, to: url, trip: trip, completion: { answer?($0); answer = nil })
        }
    }
}

/// Makes a SwiftUI row draggable to Finder as a file promise.
struct PromiseDragArea: NSViewRepresentable {
    let item: RemoteItem?
    let model: AppModel
    let onClick: () -> Void

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ v: DragView, context: Context) { v.item = item; v.model = model; v.onClick = onClick }

    final class DragView: NSView, NSDraggingSource {
        var item: RemoteItem?
        weak var model: AppModel?
        var onClick: () -> Void = {}
        private var down: NSEvent?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { down = event }
        override func mouseUp(with event: NSEvent) { if down != nil { onClick() }; down = nil }
        override func mouseDragged(with event: NSEvent) {
            guard let start = down, let item, let model,
                  hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y) > 4 else { return }
            down = nil
            let d = NSDraggingItem(pasteboardWriter: FilePromise.make(item, model: model))
            let p = convert(event.locationInWindow, from: nil)
            d.setDraggingFrame(NSRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32), contents: Icon.image(item.file))
            beginDraggingSession(with: [d], event: start, source: self)
        }
        func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { c == .outsideApplication ? .copy : [] }
    }
}
