import AppKit
import DapplegrimCore

/// The menu bar. File commands follow the current selection.
@MainActor
final class MainMenu: NSObject, NSMenuItemValidation {
    let menu = NSMenu()
    private let model: AppModel
    private var enabled: [NSMenuItem: () -> Bool] = [:]
    private var checked: [NSMenuItem: () -> Bool] = [:]
    /// Commands that have nothing to do with the files, and so also work from the mirror window.
    private var global: Set<NSMenuItem> = []
    private func everywhere(_ i: NSMenuItem) -> NSMenuItem { global.insert(i); return i }

    init(_ model: AppModel) {
        self.model = model
        super.init()
        let b = model.browser
        // The Apps page takes the place of the folder, so file commands have nothing to act on there.
        let apps = model.apps, files = { !apps.isShowing }, tools = { model.devices.connection?.tools != nil }
        let one = { files() && b.selected.count == 1 && !b.isSpent }, some = { files() && !b.selection.isEmpty && !b.isSpent }, ready = { model.devices.connection != nil }
        add("Dapplegrim", [system("About Dapplegrim", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
                           item("Check for Updates…", "", { true }) { model.updates.checkNow() }, .separator(),
                           system("Hide Dapplegrim", #selector(NSApplication.hide(_:)), "h"), system("Quit Dapplegrim", #selector(NSApplication.terminate(_:)), "q")])
        add("File", [item("New Folder…", "N", { ready() && files() }) { model.newFolder() },
                     item("Send Files to Phone…", "o", { ready() && files() }) { model.pickAndUpload() },
                     item("Install App on Phone…", "", tools) { model.pickAndInstall() },
                     everywhere(item("Copy Screenshot of Phone", "C", tools) { model.takeScreenshot() }),
                     everywhere(item("Mirror Phone", "M", tools) { model.mirrorPhone() }),
                     item("Set Up USB Debugging…", "", { model.devices.connection != nil && model.devices.connection?.tools == nil }) { model.devices.setUpDebugging() }, .separator(),
                     item("Open", "\r", one) { if let f = b.selected.first { model.open(f) } },
                     item("Quick Look", "y", { model.preview.isVisible || some() }) { model.togglePreview() },
                     item("Save to Mac Downloads", "s", some) { model.saveToDownloads(b.selected) },
                     item("Save to…", "S", some) { model.chooseAndSave(b.selected) }, .separator(),
                     item("Rename…", "", one) { if let f = b.selected.first { model.rename(f) } },
                     item("Move…", "", some) { model.startMoving(b.selected) },
                     item("Delete…", "\u{8}", some) { model.delete(b.selected) }, .separator(),
                     system("Close Window", #selector(NSWindow.performClose(_:)), "w")])
        add("Edit", [system("Cut", #selector(NSText.cut(_:)), "x"), system("Copy", #selector(NSText.copy(_:)), "c"),
                     system("Paste", #selector(NSText.paste(_:)), "v"), system("Select All", #selector(NSText.selectAll(_:)), "a"), .separator(),
                     item("Filter This Folder", "f", ready) { if apps.isShowing { apps.filterRequests += 1 } else { b.isSearching = true } }])
        let sort = submenu("Sort By", Arrangement.Sort.allCases.map { s in
            item(s.title, "", checked: { b.arrangement.sort == s }) { b.arrangement.sort = s }
        } + [.separator(), item("Ascending", "", checked: { b.arrangement.ascending }) { b.arrangement.ascending = true },
             item("Descending", "", checked: { !b.arrangement.ascending }) { b.arrangement.ascending = false }])
        let group = submenu("Group By", Arrangement.Group.allCases.map { g in
            item(g.title, "", checked: { b.arrangement.group == g }) { b.arrangement.group = g }
        })
        add("View", [item("as List", "1", checked: { b.viewMode == .list }) { b.viewMode = .list },
                     item("as Grid", "2", checked: { b.viewMode == .grid }) { b.viewMode = .grid }, .separator(),
                     item("Larger Pictures", "+", { b.viewMode == .grid }) { b.resizeIcons(by: 30) },
                     item("Smaller Pictures", "-", { b.viewMode == .grid }) { b.resizeIcons(by: -30) }, .separator(), sort, group, .separator(),
                     item("Show Hidden Files", ".", checked: { b.showHidden }) { b.showHidden.toggle() },
                     item("Refresh", "r", ready) { model.refresh() }])
        add("Go", [item("Back", "[", { apps.isShowing || !b.history.isEmpty }) { if apps.isShowing { apps.isShowing = false } else { b.back() } },
                   item("Enclosing Folder", "\u{F700}", { files() && b.parent != nil }) { b.up() }, .separator(),
                   item("Apps", "A", tools) { apps.isShowing = true }])
        add("Window", [system("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
    }

    private func add(_ title: String, _ items: [NSMenuItem]) { menu.addItem(submenu(title, items)) }
    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: ""), m = NSMenu(title: title)
        items.forEach(m.addItem)
        top.submenu = m
        return top
    }
    private func system(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem { NSMenuItem(title: title, action: action, keyEquivalent: key) }
    private func item(_ title: String, _ key: String, _ isEnabled: @escaping () -> Bool = { true }, checked isOn: (() -> Bool)? = nil, run: @escaping () -> Void) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(runItem(_:)), keyEquivalent: key)
        i.target = self
        i.representedObject = run
        enabled[i] = isEnabled
        checked[i] = isOn
        return i
    }

    @objc private func runItem(_ i: NSMenuItem) { (i.representedObject as? () -> Void)?() }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if let isOn = checked[i] { i.state = isOn() ? .on : .off }
        // While a dialog is open or text is being edited, ⌘⌫ and ⌘↑ belong to the text.
        if NSApp.modalWindow != nil { return false }
        if NSApp.keyWindow is MirrorWindow { return global.contains(i) && enabled[i]?() ?? true }
        // Nothing here should act on files behind a sheet or another window.
        if !model.preview.isVisible || i.keyEquivalent != "y" {
            guard let window = NSApp.keyWindow as? BrowserWindow, window.attachedSheet == nil else { return false }
        }
        if NSApp.keyWindow?.firstResponder is NSTextView, ["\u{8}", "\u{F700}", "\r"].contains(i.keyEquivalent) { return false }
        return enabled[i]?() ?? true
    }
}

extension Arrangement.Sort {
    var title: String {
        switch self { case .name: "Name"; case .date: "Date Modified"; case .size: "Size"; case .kind: "Kind" }
    }
}

extension Arrangement.Group {
    var title: String {
        switch self { case .none: "None"; case .kind: "Kind"; case .date: "Date"; case .size: "Size" }
    }
}
