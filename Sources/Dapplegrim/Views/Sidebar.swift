import AppKit
import DapplegrimCore
import SwiftUI

struct Sidebar: View {
    let model: AppModel

    var body: some View {
        GeometryReader { g in
            VStack(alignment: .leading, spacing: 0) {
                WindowDrag().frame(height: 40)
                card.padding(.horizontal, 12)
                ScrollView {
                    VStack(spacing: 2) {
                        row("All files", "iphone.gen3", BrowserModel.home)
                        ForEach(model.shortcuts, id: \.self) { p in row((p as NSString).lastPathComponent, icon(p), p) }
                        ForEach(model.volumes, id: \.self) { row("SD Card", "sdcard", $0) }
                        if model.devices.connection?.tools != nil {
                            Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.horizontal, 9).padding(.vertical, 8)
                            row("Apps", "square.grid.2x2", isOpen: model.apps.isShowing) { model.apps.isShowing = true }
                        }
                    }.padding(.horizontal, 12).padding(.vertical, 14)
                }
                if let v = model.updates.available { update(v).padding(.horizontal, 12).padding(.bottom, 12) }
                // Only where there is room to spare below the folders.
                if g.size.height > CGFloat(model.shortcuts.count + model.volumes.count + 1) * 32 + (model.updates.available == nil ? 230 : 330) + (model.devices.connection?.tools == nil ? 0 : 49) {
                    HorsePortrait().frame(width: 72).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .background(Color(nsColor: Brand.sidebar))
    }

    private func update(_ version: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Dapplegrim \(version) is available").font(.system(size: 12, weight: .semibold, design: .rounded)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("See what’s new") { model.updates.open() }.foregroundStyle(Color(nsColor: Brand.orange)).fontWeight(.semibold)
                Button("Not now") { model.updates.putOff() }.foregroundStyle(Color(nsColor: Brand.mist))
            }.buttonStyle(.plain).font(.system(size: 12, design: .rounded))
        }
        .foregroundStyle(.white).padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: Brand.card), in: RoundedRectangle(cornerRadius: 11))
    }

    @ViewBuilder private var card: some View {
        if model.devices.all.count > 1 {
            Menu {
                ForEach(model.devices.all) { d in Button("\(d.name) (\(d.serial.suffix(4)))") { model.devices.select(d.serial) } }
            } label: { cardContent }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help("Switch phone")
        } else { cardContent }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.devices.current?.name ?? "Phone").font(.system(size: 14, weight: .bold, design: .rounded)).lineLimit(1)
                Spacer(minLength: 0)
                if model.devices.all.count > 1 { Image(systemName: "chevron.up.chevron.down").font(.caption2) }
            }
            if let space = model.space {
                Capsule().fill(.white.opacity(0.16)).frame(height: 5).overlay(alignment: .leading) {
                    GeometryReader { g in
                        Capsule().fill(Color(nsColor: space.used > 0.9 ? Brand.orange : .hex(0x9CCBC5))).frame(width: max(5, g.size.width * space.used))
                    }
                }.accessibilityHidden(true)
                Text("\(space.free.formatted(.byteCount(style: .file))) free").font(.caption).foregroundStyle(Color(nsColor: Brand.mist))
            }
        }
        .foregroundStyle(.white).padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: Brand.card), in: RoundedRectangle(cornerRadius: 11)).contentShape(Rectangle())
    }

    private func row(_ title: String, _ icon: String, _ path: String) -> some View {
        row(title, icon, isOpen: model.browser.path == path && !model.apps.isShowing) { model.show(path) }
    }

    private func row(_ title: String, _ icon: String, isOpen: Bool, go: @escaping () -> Void) -> some View {
        Button(action: go) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 13, weight: .medium)).frame(width: 18)
                Text(title).font(.system(size: 13, weight: isOpen ? .bold : .medium, design: .rounded)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isOpen ? Color(nsColor: Brand.ink) : Color(nsColor: Brand.mist))
            .padding(.horizontal, 9).frame(height: 30)
            .background(isOpen ? Color(nsColor: Brand.orange) : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private func icon(_ p: String) -> String {
        switch (p as NSString).lastPathComponent {
        case "Download": "arrow.down"
        case "Camera": "camera"
        case "Screenshots": "camera.viewfinder"
        case "Pictures": "photo"
        case "Movies": "film"
        case "Music": "music.note"
        default: "doc"
        }
    }
}
