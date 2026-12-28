import DapplegrimCore
import Foundation
import Observation

/// A phone that is ready to use, and what can be done with it.
struct Connection: Sendable {
    let serial: String
    let files: any PhoneFiles
    /// Missing when the phone is connected without USB debugging.
    let tools: (any PhoneTools)?
}

/// Keeps track of which phones are plugged in, and how to reach each one: through adb when USB
/// debugging is on, and otherwise through the phone's own File transfer mode.
@MainActor @Observable
final class DeviceStore {
    private(set) var adb: ADB?
    /// The devices the app shows. Emulators are left out unless `showsEmulators` is on.
    private(set) var all: [Device] = []
    private(set) var selected: String?
    /// A phone macOS sees over USB that adb does not list.
    private(set) var unlisted: USBPhone?
    private(set) var isInstallingADB = false
    /// A phone had USB debugging on at some point since the app opened, so quitting reminds about it.
    @ObservationIgnored private(set) var sawDebugging = false
    /// The setup guide is open on top of another device's files.
    var isSettingUp = false
    var hiddenNotice: String?
    /// Nobody moves files to an emulator, and one that is open would hide the setup guide from a
    /// phone that isn't showing up. The tests run on emulators, and so can anyone working on the app:
    /// `defaults write org.dapplegrim.Dapplegrim showEmulators -bool YES`.
    @ObservationIgnored var showsEmulators = UserDefaults.standard.bool(forKey: "showEmulators")
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private var polling: Task<Void, Never>?
    /// Phones in use without USB debugging. Kept while they are plugged in, because each holds the cable.
    private var sharing: [String: MTPPhone] = [:]
    @ObservationIgnored var share: (String) -> MTPPhone = { MTPPhone(serial: $0) }

    var current: Device? { all.first { $0.serial == selected } }
    /// Everything shown except emulators, which never need setting up.
    var phones: [Device] { all.filter { !$0.serial.hasPrefix("emulator-") } }
    var awaitingApproval: Device? { phones.first { $0.state == .unauthorized } }

    /// What a plugged-in phone still needs, so it isn't hidden behind another device.
    var notice: String? {
        if let unlisted, !unlisted.debuggingOn { return "\(unlisted.name) is plugged in, but USB debugging is off." }
        if awaitingApproval != nil { return "Your phone is waiting. Unlock it and tap Allow." }
        return nil
    }
    var connection: Connection? {
        guard let current, current.state == .ready else { return nil }
        return reach(current.serial)
    }

    /// Tests put a stand-in for a real phone here.
    @ObservationIgnored var standIn: ((String) -> Connection)?

    /// The way to a phone, whether or not it is the one on screen.
    func reach(_ serial: String) -> Connection? {
        if let standIn { return standIn(serial) }
        if let phone = sharing[serial] { return Connection(serial: serial, files: phone, tools: nil) }
        guard let adb else { return nil }
        let phone = ADBPhone(adb: adb, serial: serial)
        return Connection(serial: serial, files: phone, tools: phone)
    }

    func start() {
        locateADB()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() { polling?.cancel() }

    /// Lets go of phones in File transfer mode, so other apps can use them.
    func disconnect() async {
        let phones = sharing.values
        sharing = [:]
        for p in phones { await p.close() }
    }

    func select(_ serial: String) {
        guard serial != selected else { return }
        selected = serial
        onChange()
    }

    private func refresh() async {
        let attached = await Task.detached { USBPhone.attached() }.value
        guard !Task.isCancelled else { return }
        guard let adb else { return apply([], attached) }
        guard let found = try? await adb.devices() else { return note(attached) }
        apply(found, attached)
    }

    func apply(_ listed: [Device], _ attached: [USBPhone]) {
        var found = showsEmulators ? listed : listed.filter { !$0.serial.hasPrefix("emulator-") }
        let before = connection.map { [$0.serial, $0.tools == nil ? "sharing" : "debugging"] }
        found += updateSharing(attached.filter { phone in !listed.contains { $0.serial == phone.serial } })
        let wasReady = Set(all.filter { $0.state == .ready }.map(\.serial))
        if found != all { all = found }
        note(attached)
        // The phone the user was just setting up is the one they want to see.
        if isSettingUp, let phone = phones.first(where: { $0.state == .ready && !wasReady.contains($0.serial) }) {
            selected = phone.serial
            isSettingUp = false
        }
        if current == nil { selected = found.first?.serial }
        // A phone awaiting approval should not hide one that is ready to use.
        if connection == nil, let ready = found.first(where: { $0.state == .ready }) { selected = ready.serial }
        // The same phone can come back another way, when USB debugging is switched on or off.
        if connection.map({ [$0.serial, $0.tools == nil ? "sharing" : "debugging"] }) != before { onChange() }
    }

    /// With debugging on, adb is about to list the phone or is waiting for the user to tap Allow.
    private func updateSharing(_ attached: [USBPhone]) -> [Device] {
        let usable = attached.filter { $0.sharesFiles && $0.serial != nil && (!$0.debuggingOn || adb == nil) }
        let serials = Set(usable.compactMap(\.serial))
        for (serial, phone) in sharing where !serials.contains(serial) {
            sharing[serial] = nil
            Task { await phone.close() }
        }
        for s in serials where sharing[s] == nil { sharing[s] = share(s) }
        return usable.map { Device(serial: $0.serial!, state: .ready, model: $0.name) }
    }

    /// Phones with debugging off come first, because those need the user to do something.
    func note(_ attached: [USBPhone]) {
        let missing = attached.filter { phone in !all.contains { $0.serial == phone.serial } }
        let phone = missing.first { !$0.debuggingOn } ?? missing.first
        if phone != unlisted { unlisted = phone }
        if phones.contains(where: { sharing[$0.serial] == nil }) || attached.contains(where: \.debuggingOn) { sawDebugging = true }
    }

    func locateADB() { adb = ADB.locate(custom: UserDefaults.standard.string(forKey: "adbPath")) }

    func installADB() async throws {
        guard !isInstallingADB else { return }
        isInstallingADB = true
        defer { isInstallingADB = false }
        try await PlatformTools.install()
        locateADB()
    }

    func useADB(at url: URL) throws {
        guard url.lastPathComponent == "adb", FileManager.default.isExecutableFile(atPath: url.path) else {
            throw ADBError.failed("That file isn’t adb.")
        }
        UserDefaults.standard.set(url.path, forKey: "adbPath")
        locateADB()
    }
}
