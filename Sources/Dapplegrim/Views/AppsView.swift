import AppKit
import DapplegrimCore
import SwiftUI

/// The apps installed on the phone, in place of a folder.
struct AppsView: View {
    let model: AppModel
    @Bindable var apps: AppsModel
    @FocusState private var isTyping: Bool
    @State private var isDropping = false

    var body: some View {
        let visible = apps.visible
        VStack(spacing: 0) {
            header(visible.count)
            Divider()
            ZStack {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { AppRow(model: model, app: $0, isBusy: apps.busy.contains($0.package)) }
                        if !visible.isEmpty {
                            Text("Android tells a computer an app’s package name, not the name under its icon. The apps the phone came with are left out.")
                                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 12)
                        }
                    }.padding(.horizontal, 8).padding(.vertical, 6)
                }
                overlay(isEmpty: visible.isEmpty).frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
                if isDropping {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(Color(nsColor: Brand.orange), lineWidth: 4).padding(8).allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in model.installApps(urls) } isTargeted: { isDropping = $0 }
        }
        .background(Color(nsColor: Brand.paper))
        .onChange(of: apps.filterRequests) { isTyping = true }
    }

    private func header(_ count: Int) -> some View {
        HStack(spacing: 4) {
            HeaderButton(title: "Back to Files", icon: "chevron.left") { apps.isShowing = false }
            Text("Apps").font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(Color(nsColor: Brand.heading)).padding(.leading, 4)
            if !apps.all.isEmpty { Text(count.formatted()).font(.system(size: 13, design: .rounded)).foregroundStyle(.secondary).monospacedDigit().padding(.leading, 4) }
            if apps.isLoading { ProgressView().controlSize(.small).scaleEffect(0.7) }
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter apps", text: $apps.filter).textFieldStyle(.plain).focused($isTyping).onExitCommand { apps.filter = ""; isTyping = false }
                if !apps.filter.isEmpty {
                    Button("Stop filtering", systemImage: "xmark.circle.fill") { apps.filter = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .font(.callout).padding(.horizontal, 8).frame(width: 190, height: 28)
            .background(Color(nsColor: Brand.strip), in: RoundedRectangle(cornerRadius: 8))
            Menu {
                Picker("Sort By", selection: $apps.sort) { ForEach(AppsModel.Sort.allCases, id: \.self) { Text($0.title) } }.pickerStyle(.inline)
            } label: { Image(systemName: "arrow.up.arrow.down").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(nsColor: Brand.heading)) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 30, height: 28).help("Sort").accessibilityLabel("Sort")
            HeaderButton(title: "Refresh", icon: "arrow.clockwise") { model.refresh() }
            Button { model.pickAndInstall() } label: { Label("Install app", systemImage: "plus") }.buttonStyle(BrandButton()).fixedSize().padding(.leading, 6)
                .help("Install an APK from this Mac. You can also drop one here.")
        }
        .padding(.leading, 10).padding(.trailing, 14).frame(height: 52)
        .background(WindowDrag())
    }

    @ViewBuilder private func overlay(isEmpty: Bool) -> some View {
        if let e = apps.loadError {
            ContentUnavailableView("Can’t list the apps", systemImage: "exclamationmark.triangle", description: Text(e))
        } else if isEmpty, apps.isLoading {
            ProgressView()
        } else if isEmpty, !apps.filter.isEmpty {
            ContentUnavailableView.search(text: apps.filter)
        } else if isEmpty {
            ContentUnavailableView("No apps installed", systemImage: "square.grid.2x2", description: Text("Only apps someone installed are listed, not the ones the phone came with. Drop an APK here to install it."))
        }
    }
}

private struct AppRow: View {
    let model: AppModel
    let app: PhoneApp
    let isBusy: Bool
    @State private var isOver = false

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: "app.fill").font(.system(size: 22)).foregroundStyle(Color(nsColor: Brand.heading).opacity(0.75)).frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.package).font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(1).truncationMode(.middle)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if isBusy { ProgressView().controlSize(.small).frame(width: 30, height: 28) } else {
                if isOver { Button("Open on Phone") { model.openOnPhone(app) }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(Color(nsColor: Brand.heading)).padding(.trailing, 4) }
                Menu { actions } label: { Image(systemName: "ellipsis.circle").font(.system(size: 14, weight: .medium)).foregroundStyle(Color(nsColor: Brand.heading)) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 30, height: 28).help("More for \(app.package)").accessibilityLabel("More for \(app.package)")
            }
        }
        .padding(.horizontal, 8).frame(height: 46)
        .background(isOver ? Color(nsColor: Brand.strip) : .clear, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
        .onHover { isOver = $0 }
        .contextMenu { if !isBusy { actions } }
    }

    private var detail: String? {
        let parts = [app.version.map { "Version " + $0 }, app.updated.map { "Updated " + $0.formatted(.relative(presentation: .named)) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder private var actions: some View {
        Button("Open on Phone") { model.openOnPhone(app) }
        Button("Stop") { model.stop(app) }
        Divider()
        Button("Save APK to Mac Downloads") { model.saveAPK(app) }
        Button("Copy Package Name") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(app.package, forType: .string)
        }
        Divider()
        Button("Copy Logs") { model.copyLogs(app) }
        Button("Copy Last Crash") { model.copyLastCrash(app) }
        Divider()
        Button("Erase App Data…") { model.clearData(app) }
        Button("Uninstall…") { model.uninstall(app) }
    }
}
