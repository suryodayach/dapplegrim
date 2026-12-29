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

/// What someone wants to use the app for, which decides how their phone is set up.
enum SetupWay: String { case files, everything }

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
    var isSettingUp = false { didSet { if !isSettingUp { wayForNow = nil } } }
    private var chosenWay: SetupWay?
    /// Set while the guide is open to turn on USB debugging for a phone that already shares its files.
    private var wayForNow: SetupWay?
    private var pluggedInBrand: String?
    /// A phone that is plugged in has USB debugging on.
    private var debuggingIsOn = false
    @ObservationIgnored private let defaults: UserDefaults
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        chosenWay = defaults.string(forKey: "setupWay").flatMap(SetupWay.init)
    }

    /// Until someone chooses, a phone that has USB debugging on shows what they are after.
    var way: SetupWay {
        get { wayForNow ?? chosenWay ?? (awaitingApproval != nil || unlisted?.debuggingOn == true ? .everything : .files) }
        set {
            if wayForNow != nil { wayForNow = newValue; return }
            chosenWay = newValue
            defaults.set(newValue.rawValue, forKey: "setupWay")
        }
    }
    var hasChosen: Bool { chosenWay != nil }
    /// The guide was opened to add USB debugging to a phone that already works.
    var isAddingDebugging: Bool { wayForNow == .everything }
    /// The phone in use just went away. It does for a few seconds whenever its USB mode is switched.
    private(set) var isSwitching = false
    /// False until the first look for phones is over, just after the app opens.
    private(set) var hasLooked = false
    @ObservationIgnored var switchingTime = Duration.seconds(10)
    @ObservationIgnored private var switching: Task<Void, Never>?
    @ObservationIgnored private var checksWithoutFiles = 0

    private func updateSwitching(wasConnected: Bool) {
        if connection != nil || awaitingApproval != nil { endSwitching(); return }
        if wasConnected {
            isSwitching = true; checksWithoutFiles = 0
            switching?.cancel()
            switching = Task { [weak self, switchingTime] in
                try? await Task.sleep(for: switchingTime)
                if !Task.isCancelled { self?.endSwitching() }
            }
        } else if isSwitching, let unlisted, !unlisted.debuggingOn {
            // It is back, but not sharing anything. The guide says what to do about that.
            checksWithoutFiles += 1
            if checksWithoutFiles > 1 { endSwitching() }
        }
    }
    private func endSwitching() {
        switching?.cancel(); switching = nil
        if isSwitching { isSwitching = false }
    }

    func setUpDebugging() { wayForNow = .everything; isSettingUp = true }
    /// The maker of a phone that is plugged in, as the setup guide lists it.
    var brand: String? { unlisted?.brand ?? pluggedInBrand }

    var current: Device? { all.first { $0.serial == selected } }
    /// Everything shown except emulators, which never need setting up.
    var phones: [Device] { all.filter { !$0.serial.hasPrefix("emulator-") } }
    /// Phones adb can see, whether or not it is allowed in yet.
    var debuggingPhones: [Device] { phones.filter { sharing[$0.serial] == nil } }
    var awaitingApproval: Device? { phones.first { $0.state == .unauthorized } }

    /// What a plugged-in phone still needs, so it isn't hidden behind another device.
    var notice: String? {
        if let unlisted, !unlisted.debuggingOn { return "\(unlisted.name) is plugged in, but isn’t sharing its files." }
        if awaitingApproval != nil { return "Your phone is waiting. Unlock it and tap Allow." }
        if adbIsDown, debuggingIsOn { return "adb has stopped answering, so only moving files works for now. Quitting and opening Dapplegrim again may help." }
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
        let found = try? await adb.devices()
        guard !Task.isCancelled else { return }
        apply(heard(found), attached)
    }

    /// What adb listed last, and how often in a row it has failed to answer since.
    @ObservationIgnored private var lastListed: [Device] = []
    @ObservationIgnored private var missedAnswers = 0
    /// adb is there but doesn't answer, so phones are reached without it where they can be.
    private(set) var adbIsDown = false
    /// Whether something is being copied.
    @ObservationIgnored var isBusy: () -> Bool = { false }

    /// Takes adb's answer, or nil for none. One missed answer is a blip, and the phones it knew stay.
    /// After that it counts as broken, which must not keep a phone in File transfer mode from showing up.
    func heard(_ listed: [Device]?) -> [Device] {
        // When adb answers again, a copy that is going on without it is left to finish first.
        if listed != nil, adbIsDown, isBusy() { return lastListed }
        if let listed { lastListed = listed; missedAnswers = 0 } else { missedAnswers += 1 }
        let down = missedAnswers > 1
        if down { lastListed = [] }
        if down != adbIsDown { adbIsDown = down }
        return lastListed
    }

    func apply(_ listed: [Device], _ attached: [USBPhone]) {
        var found = showsEmulators ? listed : listed.filter { !$0.serial.hasPrefix("emulator-") }
        let before = connection.map { [$0.serial, $0.tools == nil ? "sharing" : "debugging"] }
        let shared = updateSharing(attached, listed)
        found = found.filter { sharing[$0.serial] == nil } + shared
        let wasReady = Set(debuggingPhones.filter { $0.state == .ready }.map(\.serial)), wasSharing = Set(sharing.keys)
        if found != all { all = found }
        note(attached)
        // The phone the user was just setting up is the one they want to see.
        let done = way == .files ? phones.filter { !wasSharing.contains($0.serial) } : debuggingPhones
        if isSettingUp, let phone = done.first(where: { $0.state == .ready && !wasReady.contains($0.serial) }) {
            selected = phone.serial
            isSettingUp = false
        }
        if current == nil { selected = found.first?.serial }
        // A phone awaiting approval should not hide one that is ready to use.
        if connection == nil, let ready = found.first(where: { $0.state == .ready }) { selected = ready.serial }
        updateSwitching(wasConnected: before != nil)
        // The same phone can come back another way, when USB debugging is switched on or off.
        if connection.map({ [$0.serial, $0.tools == nil ? "sharing" : "debugging"] }) != before { onChange() }
    }

    /// With debugging on, adb is about to list the phone or is waiting for the user to tap Allow.
    /// Someone who said they only want to move files doesn't have to.
    private func updateSharing(_ attached: [USBPhone], _ listed: [Device]) -> [Device] {
        let usable = attached.filter { phone in
            guard phone.sharesFiles, phone.serial != nil else { return false }
            guard let state = listed.first(where: { $0.serial == phone.serial })?.state else { return !phone.debuggingOn || adb == nil || adbIsDown }
            return state != .ready && (wayForNow ?? chosenWay) == .files
        }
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
        if !hasLooked { hasLooked = true }
        let missing = attached.filter { phone in !all.contains { $0.serial == phone.serial } }
        let phone = missing.first { !$0.debuggingOn } ?? missing.first
        if phone != unlisted { unlisted = phone }
        let maker = attached.lazy.compactMap(\.brand).first
        if maker != pluggedInBrand { pluggedInBrand = maker }
        let debugging = attached.contains(where: \.debuggingOn)
        if debugging != debuggingIsOn { debuggingIsOn = debugging }
        if !debuggingPhones.isEmpty || attached.contains(where: \.debuggingOn) { sawDebugging = true }
    }

    func locateADB() { adb = ADB.locate(custom: UserDefaults.standard.string(forKey: "adbPath")) }

    func installADB() async throws {
        guard !isInstallingADB else { return }
        isInstallingADB = true
        defer { isInstallingADB = false }
        try await PlatformTools.install()
        locateADB()
    }

    func useADB(at url: URL) async throws {
        guard url.lastPathComponent == "adb", FileManager.default.isExecutableFile(atPath: url.path) else {
            throw ADBError.failed("That file isn’t adb.")
        }
        _ = try await ADB(executable: url).version()
        UserDefaults.standard.set(url.path, forKey: "adbPath")
        locateADB()
    }
}
