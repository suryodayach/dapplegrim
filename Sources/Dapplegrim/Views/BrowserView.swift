import DapplegrimCore
import SwiftUI

struct BrowserView: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            if model.devices.connection != nil { Sidebar(model: model).frame(width: 212) }
            VStack(spacing: 0) {
                if model.devices.connection != nil { if model.apps.isShowing { AppsView(model: model, apps: model.apps) } else { folder } }
                else if model.devices.isSwitching { SwitchingScene() }
                else if !model.devices.hasLooked { OpeningScene() }
                else { SetupGuide(model: model) }
                TransferStrip(model: model)
            }
        }
        .frame(minWidth: 820, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
        .ignoresSafeArea()
        .sheet(isPresented: $model.showGuide) {
            VStack(spacing: 0) {
                FinishGuide()
                Button("Done") { model.showGuide = false }.buttonStyle(BrandButton()).keyboardShortcut(.defaultAction).padding()
            }.frame(width: 440)
        }
        .sheet(isPresented: Binding(get: { model.devices.isSettingUp }, set: { model.devices.isSettingUp = $0 })) {
            SetupGuide(model: model).frame(width: 860, height: 600).overlay(alignment: .topTrailing) {
                Button("Close") { model.devices.isSettingUp = false }.buttonStyle(BrandButton(role: .quiet)).keyboardShortcut(.cancelAction).padding(16)
            }
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: { Text(model.message ?? "") }
    }

    private var folder: some View {
        VStack(spacing: 0) {
            FolderHeader(model: model, browser: model.browser)
            Divider()
            if let notice = model.devices.notice, notice != model.devices.hiddenNotice { banner(notice) }
            ZStack(alignment: .bottom) {
                files
                overlay.allowsHitTesting(false)
                if let moving = model.moving, model.drop == nil { MoveBar(model: model, moving: moving) }
                else if model.browser.selection.count > 1, !model.browser.isSpent, !model.isPreviewing, model.drop == nil { SelectionBar(model: model) }
                else if let f = model.unopened, model.browser.selection == [f.path], model.drop == nil { UnopenedNote(model: model, file: f).id(f.path) }
                if let drop = model.drop { dropping(drop).allowsHitTesting(false) }
            }
        }
        .background(Color(nsColor: Brand.paper))
    }

    /// A folder can be dropped on, so the picture only covers the files when there are none to aim at.
    @ViewBuilder private func dropping(_ drop: AppModel.Drop) -> some View {
        let what = drop.count == 1 ? "1 file" : "\(drop.count.formatted()) files"
        if model.browser.sections.contains(where: { $0.files.contains(where: \.isDirectory) }) {
            Label("Drop to send \(what) to \(drop.folder)", systemImage: "arrow.up").font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(nsColor: Brand.ink)).padding(.horizontal, 18).padding(.vertical, 11)
                .background(Color(nsColor: Brand.orange), in: Capsule()).shadow(color: .black.opacity(0.2), radius: 10, y: 4).padding(.bottom, 18)
        } else {
            DropScene(count: drop.count, what: what, place: "\(drop.folder) on \(model.devices.current?.name ?? "the phone")")
        }
    }

    private func banner(_ notice: String) -> some View {
        HStack {
            Label(notice, systemImage: "cable.connector").font(.callout.weight(.medium))
            Spacer()
            Button("Set Up Phone…") { model.devices.isSettingUp = true }.buttonStyle(BrandButton(role: .quiet))
            Button { model.devices.hiddenNotice = notice } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).accessibilityLabel("Hide this message")
        }
        .padding(.horizontal, 14).padding(.vertical, 8).background(Color(nsColor: Brand.orange).opacity(0.2))
    }

    @ViewBuilder var files: some View {
        let b = model.browser
        switch b.viewMode {
        case .list: FileListView(model: model, sections: b.sections, selection: b.selection, isSpent: b.isSpent, arrangement: b.arrangement)
        case .grid: FileGridView(model: model, sections: b.sections, selection: b.selection, isSpent: b.isSpent, iconSize: b.iconSize, refreshCount: b.refreshCount)
        }
    }

    @ViewBuilder private var overlay: some View {
        let b = model.browser
        Group {
            if let e = b.loadError {
                ContentUnavailableView("Can’t open this folder", systemImage: "lock", description: Text(e))
            } else if b.isLoading && b.sections.isEmpty {
                ProgressView()
            } else if b.sections.isEmpty {
                if !b.filter.isEmpty { ContentUnavailableView.search(text: b.filter) } else { EmptyFolder() }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Says why a double-click did nothing, and offers what does make sense.
private struct UnopenedNote: View {
    let model: AppModel
    let file: RemoteFile

    var body: some View {
        HStack(spacing: 12) {
            Text(file.kind == .app ? "Android apps don’t open on a Mac" : "This kind of file doesn’t open with a double-click")
                .font(.system(size: 13, design: .rounded)).foregroundStyle(.white).padding(.leading, 8)
            Button { model.saveToDownloads([file]); model.unopened = nil } label: { Label("Save to Mac", systemImage: "arrow.down") }.buttonStyle(BrandButton())
        }
        .fixedSize().padding(8).background(Color(nsColor: Brand.bar), in: RoundedRectangle(cornerRadius: 13))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 5).padding(.bottom, 16)
        .task { if (try? await Task.sleep(for: .seconds(4))) != nil { model.unopened = nil } }
    }
}

private struct EmptyFolder: View {
    var body: some View {
        HorseScene(isAsleep: true, horseWidth: 360) { width in
            VStack(alignment: .leading, spacing: 8) {
                Text("Nothing in here").font(.system(size: 30, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text("Drop files here to send them to the phone.").foregroundStyle(Color(nsColor: Brand.mist))
            }.padding(36).frame(maxWidth: max(width, 260), alignment: .leading)
        }.sceneCard()
    }
}

private extension View {
    /// A scene in place of the files, hiding what is behind it.
    func sceneCard() -> some View { clipShape(RoundedRectangle(cornerRadius: 16)).padding(12).background(Color(nsColor: Brand.paper)) }
}

private struct DropScene: View {
    let count: Int, what: String, place: String

    var body: some View {
        HorseScene(horseWidth: 420) { width in
            VStack(alignment: .leading, spacing: 8) {
                Text("Drop to send \(what)").font(.system(size: 30, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text("They go to \(place).").foregroundStyle(Color(nsColor: Brand.mist))
                Spacer(minLength: 12)
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .hex(0xBFDAD6))).frame(width: 92, height: 118).rotationEffect(.degrees(-9)).offset(x: -16, y: 6)
                    RoundedRectangle(cornerRadius: 10).fill(.white).frame(width: 92, height: 118).rotationEffect(.degrees(5))
                    Image(systemName: "photo").font(.system(size: 30)).foregroundStyle(Color(nsColor: .hex(0x0D4A57))).rotationEffect(.degrees(5))
                    Text(count.formatted()).font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(Color(nsColor: Brand.ink))
                        .padding(.horizontal, 9).frame(minWidth: 28, minHeight: 28).background(Color(nsColor: Brand.orange), in: Capsule()).offset(x: 46, y: -58)
                }.padding(.leading, 30)
                Spacer(minLength: 12)
            }.padding(36).frame(maxWidth: max(width, 260), alignment: .leading)
        }
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color(nsColor: Brand.orange), lineWidth: 4))
        .sceneCard()
    }
}
