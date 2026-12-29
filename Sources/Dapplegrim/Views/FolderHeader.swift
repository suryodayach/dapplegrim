import AppKit
import DapplegrimCore
import SwiftUI

/// Above the files: where you are on the left, what you can do on the right.
struct FolderHeader: View {
    let model: AppModel
    @Bindable var browser: BrowserModel
    @FocusState private var isTyping: Bool

    var body: some View {
        let tools = model.devices.connection?.tools != nil
        HStack(spacing: 4) {
            HeaderButton(title: "Back", icon: "chevron.left") { browser.back() }.disabled(browser.history.isEmpty)
            PathBar(browser: browser)
            if browser.isLoading { ProgressView().controlSize(.small).scaleEffect(0.7) }
            Spacer(minLength: 8)
            if browser.isSearching || !browser.filter.isEmpty { searchField }
            HeaderButton(title: "View as Grid", icon: "square.grid.2x2", isOn: browser.viewMode == .grid) { browser.viewMode = .grid }
            HeaderButton(title: "View as List", icon: "list.bullet", isOn: browser.viewMode == .list) { browser.viewMode = .list }
            Menu {
                Picker("Sort By", selection: $browser.arrangement.sort) { ForEach(Arrangement.Sort.allCases, id: \.self) { Text($0.title) } }.pickerStyle(.inline)
                Picker("Order", selection: $browser.arrangement.ascending) { Text("Ascending").tag(true); Text("Descending").tag(false) }.pickerStyle(.inline)
                Picker("Group By", selection: $browser.arrangement.group) { ForEach(Arrangement.Group.allCases, id: \.self) { Text($0.title) } }.pickerStyle(.inline)
                if browser.viewMode == .grid {
                    Divider()
                    Button("Larger Pictures") { browser.resizeIcons(by: 30) }
                    Button("Smaller Pictures") { browser.resizeIcons(by: -30) }
                }
            } label: { Image(systemName: "arrow.up.arrow.down").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(nsColor: Brand.heading)) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 30, height: 28).help("Sort and Group").accessibilityLabel("Sort and Group")
            if !browser.isSearching && browser.filter.isEmpty {
                HeaderButton(title: "Filter This Folder", icon: "magnifyingglass") { browser.isSearching = true }
            }
            HeaderButton(title: "New Folder", icon: "folder.badge.plus") { model.newFolder() }
            HeaderButton(title: tools ? "Copy Screenshot of Phone to the Clipboard" : "Needs USB debugging. Choose File → Set Up USB Debugging.", icon: "camera.viewfinder") { model.takeScreenshot() }.disabled(!tools)
            HeaderButton(title: tools ? "Mirror Phone" : "Needs USB debugging. Choose File → Set Up USB Debugging.", icon: "rectangle.on.rectangle") { model.mirrorPhone() }.disabled(!tools)
            Button { model.pickAndUpload() } label: { Label("Send files", systemImage: "arrow.up") }.buttonStyle(BrandButton()).fixedSize().padding(.leading, 6)
        }
        .padding(.leading, 10).padding(.trailing, 14).frame(height: 52)
        .background(WindowDrag())
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Filter this folder", text: $browser.filter).textFieldStyle(.plain).focused($isTyping).onExitCommand(perform: close)
            Button("Stop filtering", systemImage: "xmark.circle.fill", action: close).labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .font(.callout).padding(.horizontal, 8).frame(width: 170, height: 28)
        .background(Color(nsColor: Brand.strip), in: RoundedRectangle(cornerRadius: 8))
        .onAppear { isTyping = browser.isSearching }
    }
    private func close() { browser.filter = ""; browser.isSearching = false }
}

struct HeaderButton: View {
    let title: String, icon: String
    var isOn = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(Color(nsColor: Brand.heading))
                .frame(width: 30, height: 28).background(isOn ? Color(nsColor: Brand.heading).opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle()).opacity(isEnabled ? 1 : 0.35)
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Moves the window when an empty part is dragged, as a title bar does.
struct WindowDrag: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: e) } }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ v: Handle, context: Context) {}
}

/// What can be done with several files at once. For one, the right-click menu and dragging are enough.
struct SelectionBar: View {
    /// Space below the last files, so the bar never covers them for good.
    static let room: CGFloat = 76
    let model: AppModel

    var body: some View {
        let files = model.browser.selected, size = files.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) }
        HStack(spacing: 2) {
            Text("\(files.count.formatted()) selected" + (size > 0 ? ", \(size.formatted(.byteCount(style: .file)))" : ""))
                .font(.system(size: 13, design: .rounded)).foregroundStyle(.white).monospacedDigit().padding(.leading, 8).padding(.trailing, 10)
            Button { model.saveToDownloads(files) } label: { Label("Save to Mac", systemImage: "arrow.down") }
                .buttonStyle(BrandButton()).help("Save to Downloads. For another folder, choose File → Save to…")
            if files.contains(where: { !$0.isDirectory }) { Button("Quick Look") { model.togglePreview() } }
            if files.count == 1 { Button("Rename") { model.rename(files[0]) } }
            Button("Move") { model.startMoving(files) }.help("Pick these, then open the folder they should go to")
            Button("Delete") { model.delete(files) }
        }
        .buttonStyle(BrandButton(role: .plain)).fixedSize().padding(8)
        .background(Color(nsColor: Brand.bar), in: RoundedRectangle(cornerRadius: 13))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 5).padding(.bottom, 16)
    }
}

/// Files picked to be moved. It stays while folders are opened, until the right one is on screen.
struct MoveBar: View {
    let model: AppModel
    let moving: AppModel.Moving

    var body: some View {
        let what = moving.files.count == 1 ? "“\(moving.files[0].name)”" : "\(moving.files.count.formatted()) items"
        HStack(spacing: 2) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Moving \(what)").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                Text(hint).font(.system(size: 11, design: .rounded)).foregroundStyle(Color(nsColor: Brand.mist))
            }.frame(maxWidth: 300, alignment: .leading).padding(.leading, 8).padding(.trailing, 10)
            Button { model.moveHere() } label: { Label("Move Here", systemImage: "arrow.turn.right.down") }.buttonStyle(BrandButton()).disabled(!model.canMoveHere)
            Button("Cancel") { model.cancelMoving() }.buttonStyle(BrandButton(role: .plain)).keyboardShortcut(.cancelAction)
        }
        .fixedSize().padding(8)
        .background(Color(nsColor: Brand.bar), in: RoundedRectangle(cornerRadius: 13))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 5).padding(.bottom, 16)
    }

    private var hint: String {
        if model.canMoveHere { return "Into \(model.browser.title)" }
        return model.browser.path == moving.from ? "Open the folder they should go to." : "A folder can’t go inside itself."
    }
}
