import AppKit
import DapplegrimCore
import SwiftUI

struct SetupGuide: View {
    let model: AppModel
    @AppStorage("phoneBrand") private var brand = "Other"

    private static let brands: [(name: String, build: String, debugging: String)] = [
        ("Pixel", "Settings → About phone → Build number", "Settings → System → Developer options → USB debugging"),
        ("Samsung", "Settings → About phone → Software information → Build number", "Settings → Developer options (at the bottom) → USB debugging"),
        ("Motorola", "Settings → About phone → Device identifiers → Build number", "Settings → System → Developer options → USB debugging"),
        ("Xiaomi / Redmi", "Settings → About phone → OS version (or MIUI version)", "Settings → Additional settings → Developer options → USB debugging"),
        ("OnePlus / Oppo", "Settings → About device → Version → Build number (or Version No.)", "Settings → System & update (or Additional settings) → Developer options → USB debugging"),
        ("Other", "Settings → About phone → Build number", "Settings → System → Developer options → USB debugging"),
    ]
    private var steps: (name: String, build: String, debugging: String) { Self.brands.first { $0.name == brand } ?? Self.brands.last! }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Connect your phone").font(.title2.bold())
                    Text("Nothing is installed on the phone.").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Picker("What do you want to do?", selection: Binding(get: { model.devices.way }, set: { model.devices.way = $0 })) {
                        Text("Just move files").tag(SetupWay.files)
                        Text("Everything").tag(SetupWay.everything)
                    }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("What do you want to do?")
                    Text(model.devices.way == .files
                         ? "Copy files both ways, rename and delete. Nothing to set up, but you may need to tap the phone each time you plug it in."
                         : "Also take screenshots and install apps. Setting up takes a few minutes, but only once.").foregroundStyle(.secondary)
                }
                switch model.devices.way {
                case .files: filesSteps
                case .everything: debuggingSteps
                }
            }
            .padding(28).frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity)
        }
        .onChange(of: model.devices.brand, initial: true) { _, found in if let found { brand = found } }
    }

    private func notice(_ text: Text) -> some View {
        Label { text } icon: { Image(systemName: "cable.connector").foregroundStyle(.orange) }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var plugInHelp: some View {
        Text("If it doesn’t show up, try another cable, because some only charge.").foregroundStyle(.secondary)
    }

    @ViewBuilder private var filesSteps: some View {
        if let phone = model.devices.unlisted {
            notice(Text("**\(Text(verbatim: phone.name)) is plugged in, but isn’t sharing its files.** Follow step 2."))
        }
        step(1, "Plug the phone into this Mac", done: isPluggedIn) { if !isPluggedIn { plugInHelp } }
        step(2, "Choose File transfer on the phone", done: false) {
            Text("**Unlock the phone**, swipe down from the top and tap the notification about USB. Then choose **File transfer**.")
            Text("It may also be called “Transferring files”, “File transfer / Android Auto” or “MTP”. The photos-only choice, PTP, isn’t enough.").font(.caption).foregroundStyle(.secondary)
            Text("No notification? Search the phone’s Settings for “USB”.").font(.caption).foregroundStyle(.secondary)
        }
        Label("Your files appear here by themselves. Many phones forget this choice, so you may need to do step 2 each time you plug in.", systemImage: "info.circle")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var debuggingSteps: some View {
        if let phone = model.devices.unlisted, !phone.debuggingOn {
            notice(Text("**\(Text(verbatim: phone.name)) is plugged in, but USB debugging is off.** Follow step 2 to turn it on."))
        }
        step(1, "Get Android’s transfer tool", done: model.devices.adb != nil) {
            if model.devices.adb == nil {
                Text("Dapplegrim uses adb, a free tool from Google. The download is about 17 MB.")
                HStack {
                    Button(model.devices.isInstallingADB ? "Downloading…" : "Agree and Download") { model.installADB() }
                        .buttonStyle(.borderedProminent).disabled(model.devices.isInstallingADB)
                    if model.devices.isInstallingADB { ProgressView().controlSize(.small) }
                    Button("I already have adb…") { model.chooseADB() }
                }
                Link("Read Google’s SDK terms", destination: PlatformTools.termsURL).font(.caption)
            }
        }
        step(2, "Turn on USB debugging", done: model.devices.unlisted?.debuggingOn ?? !model.devices.debuggingPhones.isEmpty) {
            Picker("Phone brand", selection: $brand) { ForEach(Self.brands, id: \.name) { Text($0.name).tag($0.name) } }.frame(maxWidth: 260)
            Text("Tap this 7 times: **\(steps.build)**")
            Text("Enter your PIN if asked. Then turn on: **\(steps.debugging)**, and tap **OK**.")
            Text("Menu names vary between models. If you can’t find one, search Settings for “build number” or “USB debugging”.").font(.caption).foregroundStyle(.secondary)
            if brand == "Samsung" {
                Text("If USB debugging is greyed out, Auto Blocker is on. Turn it off in **Settings → Security and privacy → Auto Blocker**, and back on when you finish.").font(.caption).foregroundStyle(.secondary)
            }
        }
        step(3, "Plug the phone into this Mac", done: isPluggedIn) {
            if !isPluggedIn {
                Text("Your Mac hasn’t recognized a phone yet. If one is plugged in, **unlock it**, because some phones stay hidden from the Mac while locked.")
                plugInHelp
            }
        }
        step(4, "Tap Allow on the phone", done: isAllowed) {
            switch (model.devices.phones.first { $0.state != .ready })?.state {
            case .unauthorized:
                Text("Your phone is asking now. Unlock it and tap **Allow**.").foregroundStyle(.orange)
                Text("If the phone shows no question, unplug it and plug it back in.").foregroundStyle(.secondary)
            case .offline, .other: Text("The phone isn’t responding. Unplug it and plug it back in.").foregroundStyle(.orange)
            default:
                Text("The phone will ask whether to trust this Mac.")
                if model.devices.adb != nil, model.devices.unlisted?.debuggingOn == true {
                    Text("If it doesn’t ask, unplug it and plug it back in.").foregroundStyle(.secondary)
                }
            }
        }
        Label("A trusted computer can read files and install apps on the phone, so only allow your own. Some banking apps may not open while USB debugging is on. Turn it off when you finish.", systemImage: "info.circle")
            .font(.caption).foregroundStyle(.secondary)
    }

    private var isPluggedIn: Bool { !model.devices.phones.isEmpty || model.devices.unlisted != nil }
    private var isAllowed: Bool {
        model.devices.unlisted == nil && !model.devices.debuggingPhones.isEmpty && model.devices.debuggingPhones.allSatisfy { $0.state == .ready }
    }

    private func step(_ n: Int, _ title: String, done: Bool, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle").font(.title2).foregroundStyle(done ? .green : .accentColor)
                .accessibilityLabel(done ? "Step \(n), done" : "Step \(n)")
            VStack(alignment: .leading, spacing: 6) { Text(title).font(.headline); content() }
        }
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
