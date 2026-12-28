import AppKit
import DapplegrimCore
import SwiftUI

struct SetupGuide: View {
    let model: AppModel
    @AppStorage("phoneBrand") private var brand = "Other"
    @State private var isChoosing = false
    @State private var showsHelp = false

    private static let brands: [(name: String, build: String, debugging: String)] = [
        ("Pixel", "Settings → About phone → Build number", "Settings → System → Developer options → USB debugging"),
        ("Samsung", "Settings → About phone → Software information → Build number", "Settings → Developer options (at the bottom) → USB debugging"),
        ("Motorola", "Settings → About phone → Device identifiers → Build number", "Settings → System → Developer options → USB debugging"),
        ("Xiaomi / Redmi", "Settings → About phone → OS version (or MIUI version)", "Settings → Additional settings → Developer options → USB debugging"),
        ("OnePlus / Oppo", "Settings → About device → Version → Build number (or Version No.)", "Settings → System & update (or Additional settings) → Developer options → USB debugging"),
        ("Other", "Settings → About phone → Build number", "Settings → System → Developer options → USB debugging"),
    ]
    private var steps: (name: String, build: String, debugging: String) { Self.brands.first { $0.name == brand } ?? Self.brands.last! }

    /// The choice comes first, unless the phone already shows what its owner is after.
    private var showsChoice: Bool {
        let d = model.devices
        return isChoosing || !(d.hasChosen || d.isAddingDebugging || d.awaitingApproval != nil || d.unlisted?.debuggingOn == true)
    }

    var body: some View {
        HorseScene { width in
            Group {
                if showsChoice { ScrollView { choice.padding(.leading, 48).padding(.top, 76).padding(.bottom, 24) }.scrollBounceBehavior(.basedOnSize) }
                else if model.devices.way == .files { filesPage.padding(.leading, 48).padding(.top, 60) }
                else { ScrollView { debuggingPage.padding(.leading, 48).padding(.top, 56).padding(.bottom, 24) }.scrollBounceBehavior(.basedOnSize) }
            }
            .frame(width: width, alignment: .topLeading).foregroundStyle(.white)
        }
        .background(WindowDrag())
        .onChange(of: model.devices.brand, initial: true) { _, found in if let found { brand = found } }
    }

    private func title(_ t: String) -> some View {
        Text(t).font(.system(size: 34, weight: .bold, design: .rounded)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
    }
    private func quiet(_ t: some StringProtocol) -> some View { Text(t).foregroundStyle(Color(nsColor: Brand.mist)).fixedSize(horizontal: false, vertical: true) }
    private var change: some View { Button("Change what I want to do") { isChoosing = true }.buttonStyle(BrandButton(role: .quiet)) }

    // MARK: Welcome

    private var choice: some View {
        VStack(alignment: .leading, spacing: 12) {
            title(isPluggedIn ? "What do you want to do?" : "Plug in your phone")
            quiet("Dapplegrim carries files between your Android phone and this Mac. Nothing is installed on the phone.").font(.system(size: 14))
            VStack(spacing: 12) {
                card(.files, "Just move files", "Copy both ways, rename and delete.", "One tap on the phone each time you plug in")
                card(.everything, "Everything", "Also take screenshots and install apps.", "A few minutes to set up, only once")
            }.frame(maxWidth: 380).padding(.top, 14)
        }.frame(maxWidth: 460, alignment: .leading)
    }

    private func card(_ way: SetupWay, _ name: String, _ what: String, _ effort: String) -> some View {
        Button { model.devices.way = way; isChoosing = false } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 17, weight: .bold, design: .rounded))
                Text(what)
                Text(effort).fontWeight(.semibold)
            }
            .font(.system(size: 12.5)).multilineTextAlignment(.leading)
            .foregroundStyle(way == .files ? Color(nsColor: Brand.ink) : .white)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: way == .files ? Brand.orange : .hex(0x0A4550)), in: RoundedRectangle(cornerRadius: 14)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    // MARK: Just move files

    private var filesPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let phone = model.devices.unlisted {
                Label("\(phone.name) is plugged in", systemImage: "checkmark").font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            title(isPluggedIn ? "Now tap File transfer" : "Plug in your phone")
            quiet(isPluggedIn ? "Unlock the phone, swipe down and tap the USB notification. Your files appear here by themselves."
                  : "Then unlock it, tap its USB notification and choose File transfer. Your files appear here by themselves.").font(.system(size: 14))
            HStack {
                Button(isPluggedIn ? "I don’t see it" : "It doesn’t show up") { showsHelp = true }.buttonStyle(BrandButton(role: .quiet))
                    .popover(isPresented: $showsHelp, arrowEdge: .bottom) { filesHelp }
                change
            }.padding(.top, 4)
            PhoneDrawing().padding(.top, 26).frame(maxHeight: .infinity, alignment: .top).clipped()
        }.frame(maxWidth: 460, alignment: .leading)
    }

    private var filesHelp: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !isPluggedIn { Text("Try another cable, because some only charge.") }
            Text("It may be called “Transferring files”, “File transfer / Android Auto” or “MTP”. The photos-only choice, PTP, isn’t enough.")
            Text("No notification? Search the phone’s Settings for “USB”.")
            Text("Many phones forget this choice, so you may need to make it each time you plug in.")
        }.foregroundStyle(Color.primary).padding(16).frame(width: 300)
    }

    // MARK: Everything

    private var debuggingPage: some View {
        let isOn = model.devices.unlisted?.debuggingOn ?? !model.devices.debuggingPhones.isEmpty
        return VStack(alignment: .leading, spacing: 16) {
            title("Turn on USB debugging")
            HStack(spacing: 6) {
                quiet("You only do this once. Steps for")
                Picker("Phone brand", selection: $brand) { ForEach(Self.brands, id: \.name) { Text($0.name).tag($0.name) } }.labelsHidden().fixedSize()
            }
            step(1, "Tap Build number 7 times", done: isOn, current: !isOn) { quiet("\(steps.build). Enter your PIN if asked.") }
            step(2, "Switch on USB debugging", done: isOn, current: false) {
                quiet("\(steps.debugging). Then tap OK.")
                if brand == "Samsung", !isOn {
                    quiet("Greyed out? Turn off Settings → Security and privacy → Auto Blocker, and turn it back on when you finish.")
                }
            }
            step(3, isPluggedIn ? "Tap Allow on the phone" : "Plug it in and tap Allow", done: isAllowed, current: isOn && !isAllowed) { allowHelp }
            if model.devices.adb == nil { transferTool }
            change
            quiet("Can’t find a setting? Search Settings for “build number” or “USB debugging”. Some banking apps may not open while USB debugging is on, so turn it off when you finish.").font(.caption)
        }.font(.system(size: 13)).frame(maxWidth: 460, alignment: .leading)
    }

    @ViewBuilder private var allowHelp: some View {
        switch (model.devices.phones.first { $0.state != .ready })?.state {
        case .unauthorized: quiet("Your phone is asking now. Unlock it and tap Allow. If it shows no question, unplug it and plug it back in.")
        case .offline, .other: quiet("The phone isn’t responding. Unplug it and plug it back in.")
        default:
            if !isPluggedIn { quiet("Unlock the phone too, because some stay hidden from the Mac while locked. If it doesn’t show up, try another cable.") }
            else if model.devices.adb != nil, model.devices.unlisted?.debuggingOn == true { quiet("If the phone doesn’t ask, unplug it and plug it back in.") }
            else { quiet("The phone asks whether to trust this Mac. It can then read files and install apps, so only allow your own.") }
        }
    }

    private var transferTool: some View {
        VStack(alignment: .leading, spacing: 8) {
            quiet("This also needs adb, a free tool from Google. The download is about 17 MB.")
            HStack {
                Button(model.devices.isInstallingADB ? "Downloading…" : "Agree and download") { model.installADB() }.buttonStyle(BrandButton()).disabled(model.devices.isInstallingADB)
                if model.devices.isInstallingADB { ProgressView().controlSize(.small) }
                Button("I already have adb…") { model.chooseADB() }.buttonStyle(BrandButton(role: .quiet))
            }
            Link("Read Google’s SDK terms", destination: PlatformTools.termsURL).font(.caption).underline().foregroundStyle(.white)
        }
    }

    private var isPluggedIn: Bool { !model.devices.phones.isEmpty || model.devices.unlisted != nil }
    private var isAllowed: Bool {
        model.devices.unlisted == nil && !model.devices.debuggingPhones.isEmpty && model.devices.debuggingPhones.allSatisfy { $0.state == .ready }
    }

    private func step(_ n: Int, _ title: String, done: Bool, current: Bool, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Group { if done { Image(systemName: "checkmark") } else { Text("\(n)") } }
                .font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(current ? Color(nsColor: Brand.ink) : .white)
                .frame(width: 28, height: 28).background(Color(nsColor: current ? Brand.orange : .hex(0x0A4550)), in: Circle())
                .accessibilityLabel(done ? "Step \(n), done" : "Step \(n)")
            VStack(alignment: .leading, spacing: 3) { Text(title).font(.system(size: 15, weight: .bold, design: .rounded)); content() }
        }
    }
}

/// What to look for on the phone: the choice behind its USB notification.
private struct PhoneDrawing: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Use USB for").font(.system(size: 13, weight: .bold, design: .rounded))
            option("File transfer", isOn: true).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(.white, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color(nsColor: Brand.orange), lineWidth: 3))
            option("PTP", isOn: false).padding(.leading, 10)
            option("No data transfer", isOn: false).padding(.leading, 10)
        }
        .foregroundStyle(Color(nsColor: Brand.ink)).padding(18).padding(.top, 6)
        .frame(width: 264, height: 520, alignment: .top)
        .background(Color(nsColor: .hex(0xDCEFEB)), in: RoundedRectangle(cornerRadius: 24)).padding(12)
        .background(Color(nsColor: Brand.ink), in: RoundedRectangle(cornerRadius: 34))
        .accessibilityElement(children: .ignore).accessibilityLabel("The phone’s USB choices, with File transfer picked")
    }
    private func option(_ t: String, isOn: Bool) -> some View {
        HStack(spacing: 8) {
            Circle().strokeBorder(lineWidth: isOn ? 5 : 2).frame(width: 16, height: 16)
            Text(t).fontWeight(isOn ? .bold : .regular)
        }.font(.system(size: 13, design: .rounded))
    }
}

/// While a phone switches its USB mode, it is gone for a few seconds.
struct SwitchingScene: View {
    var body: some View {
        HorseScene(isNight: true) { width in
            VStack(alignment: .leading, spacing: 14) {
                Text("Back in a moment").font(.system(size: 34, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text("Your phone is changing how it connects. It disappears for a few seconds when USB debugging or File transfer is switched.").font(.system(size: 14))
                Dots()
                Text("Still waiting after 10 seconds? Unlock the phone and choose File transfer again.").font(.caption).opacity(0.8)
            }
            .foregroundStyle(Color(nsColor: Brand.mist)).padding(.leading, 48).frame(maxWidth: 440, maxHeight: .infinity, alignment: .leading).frame(width: width, alignment: .leading)
        }.background(WindowDrag())
    }
}

/// The first second or two after the app opens.
struct OpeningScene: View {
    var body: some View {
        HorseScene { width in
            VStack(alignment: .leading, spacing: 14) {
                Text("Dapplegrim").font(.system(size: 40, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text("Looking for your phone").font(.system(size: 14)).foregroundStyle(Color(nsColor: Brand.mist))
                Dots()
            }.padding(.leading, 48).frame(width: width, alignment: .leading).frame(maxHeight: .infinity)
        }.background(WindowDrag())
    }
}

private struct Dots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isUp = false
    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<3) { i in
                Circle().fill(Color(nsColor: Brand.orange)).frame(width: 11, height: 11).offset(y: isUp ? -5 : 2)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.45).repeatForever().delay(Double(i) * 0.15), value: isUp)
            }
        }.onAppear { if !reduceMotion { isUp = true } }.accessibilityHidden(true)
    }
}

struct FinishGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Turn off USB debugging").font(.title2.bold())
            Text("Do this when you don’t expect to transfer files for a while.")
            Text("1. On the phone, open **Settings → Developer options**.")
            Text("2. Tap **Revoke USB debugging authorizations** to forget this Mac.")
            Text("3. Switch **Developer options** off at the top. This turns off USB debugging too.")
            Text("Next time, switch it back on and tap Allow again.").foregroundStyle(.secondary)
        }.padding([.top, .horizontal], 24).frame(maxWidth: .infinity, alignment: .leading)
    }
}
