import DapplegrimCore
import SwiftUI

struct MenuPanel: View {
    let model: AppModel
    let openBrowser: () -> Void
    let openGuide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: 10) {
                if let notice = model.devices.notice { Label(notice, systemImage: "cable.connector").font(.callout) }
                if model.devices.all.isEmpty, model.devices.unlisted == nil {
                    Text("If a phone is plugged in, unlock it, tap its USB notification and choose File transfer.").font(.callout).foregroundStyle(.secondary)
                }
                if let m = model.message {
                    Label(m, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red).onTapGesture { model.message = nil }
                }
                if model.devices.connection != nil {
                    Text("Recent on your phone").font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(Color(nsColor: Brand.heading))
                    if model.recents.isEmpty { Text("Nothing from the last 30 days").foregroundStyle(.secondary).font(.callout) }
                    ScrollView {
                        VStack(spacing: 2) { ForEach(model.recents) { recentRow($0) } }
                    }.frame(maxHeight: 250).fixedSize(horizontal: false, vertical: model.recents.count < 6)
                    Text("Click to save, or drag it anywhere. Drop files on the Dock icon to send them.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(16)
            TransferStrip(model: model)
            HStack(spacing: 8) {
                Button(action: openBrowser) { Text(model.devices.connection == nil ? "Connect a phone" : "Open Dapplegrim").frame(maxWidth: .infinity) }.buttonStyle(BrandButton(isLarge: true))
                if model.devices.connection?.tools != nil { Button("Screenshot") { model.takeScreenshot() }.buttonStyle(BrandButton(role: .quiet, isLarge: true)).help("Copy a screenshot of the phone to the clipboard") }
                Menu("More", systemImage: "ellipsis.circle") {
                    if model.devices.connection != nil, model.devices.connection?.tools == nil {
                        Button("Set Up USB Debugging…") { openBrowser(); model.devices.setUpDebugging() }
                    } else { Button("Turn Off USB Debugging…", action: openGuide) }
                    Divider()
                    Button("Quit Dapplegrim") { NSApp.terminate(nil) }
                }.labelStyle(.iconOnly).menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).font(.title3).fixedSize()
            }.padding(16)
        }.frame(width: 340).background(Color(nsColor: Brand.paper))
    }

    private var header: some View {
        HorseScene(horseWidth: 108) { width in
            VStack(alignment: .leading, spacing: 3) {
                if model.devices.all.count > 1 {
                    Menu { ForEach(model.devices.all) { d in Button("\(d.name) (\(d.serial.suffix(4)))") { model.devices.select(d.serial) } } } label: {
                        HStack(spacing: 5) { name; Image(systemName: "chevron.up.chevron.down").font(.caption) }
                    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                } else { name }
                if model.devices.connection != nil {
                    Text("Connected" + (model.space.map { ", \($0.free.formatted(.byteCount(style: .file))) free" } ?? "")).font(.callout).foregroundStyle(Color(nsColor: Brand.mist))
                }
            }.foregroundStyle(.white).padding(16).frame(width: width, alignment: .leading)
        }.frame(height: 116)
    }
    private var name: some View { Text(status).font(.system(size: 18, weight: .bold, design: .rounded)).lineLimit(1) }

    private var status: String {
        guard let d = model.devices.current else { return model.devices.unlisted == nil ? "No phone connected" : "Phone needs setup" }
        return switch d.state {
        case .ready: d.name
        case .unauthorized: "Tap Allow on the phone"
        default: "Phone not responding"
        }
    }

    private func recentRow(_ f: RemoteFile) -> some View {
        HStack(spacing: 8) {
            Group {
                if let item = model.browser.item(f) { ThumbnailView(item: item, loader: model.thumbnails) }
            }.frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 0) {
                Text(f.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Text("\(f.modified.formatted(.relative(presentation: .named))) · \(f.size.formatted(.byteCount(style: .file)))").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.down").fontWeight(.semibold).foregroundStyle(Color(nsColor: Brand.heading))
        }
        .padding(4).contentShape(Rectangle())
        .overlay(PromiseDragArea(item: model.browser.item(f), model: model) {
            model.saveToDownloads([f])
        })
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { model.saveToDownloads([f]) }
    }
}
