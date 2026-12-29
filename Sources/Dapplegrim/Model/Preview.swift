import AppKit
import CryptoKit
import QuickLookUI

/// Temporary copies of phone files that were opened or previewed.
enum PreviewFiles {
    /// Copies to look at are made read-only. Those for the clipboard are kept apart, because what is pasted from them must not be.
    enum Use: String, CaseIterable { case preview, clipboard, pasted }
    private static func root(_ use: Use) -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("org.dapplegrim." + use.rawValue) }

    /// Each version of a file gets its own folder, so it keeps its real name.
    static func url(for item: RemoteItem, use: Use = .preview) throws -> URL {
        let id = "\(item.serial)|\(item.file.path)|\(item.file.size)|\(item.file.modified.timeIntervalSince1970)"
        let hash = SHA256.hash(data: Data(id.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return try folder(use, named: hash).appendingPathComponent(item.file.name)
    }

    /// A folder for one thing. Without a name it is a new one, as for a picture pasted from the clipboard.
    static func folder(_ use: Use, named name: String = UUID().uuidString) throws -> URL {
        let dir = root(use).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Called at launch rather than on quit, so other apps can keep files open.
    static func clear() { for use in Use.allCases { try? FileManager.default.removeItem(at: root(use)) } }
}

/// Feeds the system Quick Look panel.
@MainActor
final class PreviewController: NSObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private var urls: [URL] = []
    var onVisible: (Bool) -> Void = { _ in }
    /// A key pressed in the panel while it shows one file. Returns whether something was done with it.
    var onKey: (NSEvent) -> Bool = { _ in false }
    var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    func show(_ urls: [URL]) {
        self.urls = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.makeKeyAndOrderFront(nil)
        if panel.dataSource === self { panel.reloadData(); panel.currentPreviewItemIndex = 0 }
    }
    func close() { QLPreviewPanel.shared().orderOut(nil) }
    func attach(_ p: QLPreviewPanel) { p.dataSource = self; p.delegate = self; p.reloadData(); onVisible(true) }
    func detach(_ p: QLPreviewPanel) { p.dataSource = nil; p.delegate = nil; onVisible(false) }
    /// With several files showing, the arrow keys go through those. With one, they are free to move through the folder behind the panel.
    func previewPanel(_ p: QLPreviewPanel!, handle e: NSEvent!) -> Bool { e.type == .keyDown && urls.count == 1 && onKey(e) }

    func numberOfPreviewItems(in p: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ p: QLPreviewPanel!, previewItemAt i: Int) -> (any QLPreviewItem)! { urls[i] as NSURL }
}

/// Quick Look asks the key window's responders who controls the panel.
final class BrowserWindow: NSWindow {
    weak var preview: PreviewController?
    override func acceptsPreviewPanelControl(_ p: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { preview != nil } }
    override func beginPreviewPanelControl(_ p: QLPreviewPanel!) { MainActor.assumeIsolated { preview?.attach(p) } }
    override func endPreviewPanelControl(_ p: QLPreviewPanel!) { MainActor.assumeIsolated { preview?.detach(p) } }
}
