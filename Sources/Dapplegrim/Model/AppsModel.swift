import AppKit
import DapplegrimCore
import Observation

/// The Apps page: what is installed on the phone. Only with USB debugging on.
@MainActor @Observable
final class AppsModel {
    enum Sort: String, CaseIterable {
        case name, updated
        var title: String { self == .name ? "Name" : "Last Updated" }
    }

    /// The page is open in place of a folder.
    var isShowing = false { didSet { if isShowing, !oldValue { reload() } } }
    private(set) var all: [PhoneApp] = []
    private(set) var isLoading = false
    private(set) var loadError: String?
    /// Apps with something being done to them.
    private(set) var busy: Set<String> = []
    var filter = ""
    var sort: Sort { didSet { defaults.set(sort.rawValue, forKey: "appSort") } }
    /// Goes up when the filter field should take the keyboard.
    var filterRequests = 0

    @ObservationIgnored private var loadToken = UUID()
    @ObservationIgnored private let devices: DeviceStore
    @ObservationIgnored private let defaults: UserDefaults

    init(devices: DeviceStore, defaults: UserDefaults = .standard) {
        self.devices = devices
        self.defaults = defaults
        sort = defaults.string(forKey: "appSort").flatMap(Sort.init) ?? .name
    }

    var visible: [PhoneApp] {
        let found = filter.isEmpty ? all : all.filter { $0.package.localizedCaseInsensitiveContains(filter) }
        // The newest first, and those without a date last.
        return sort == .name ? found : found.sorted { ($0.updated ?? .distantPast, $1.package) > ($1.updated ?? .distantPast, $0.package) }
    }

    /// Another phone, or the same one reached another way.
    func reset() {
        loadToken = UUID()
        all = []; busy = []; filter = ""; loadError = nil; isLoading = false
        isShowing = false
    }

    /// Refreshes in place, keeping what is on screen until the new list arrives.
    func reload() {
        let token = UUID()
        loadToken = token
        loadError = nil
        guard let tools = devices.connection?.tools else { isLoading = false; all = []; return }
        isLoading = true
        Task {
            var found: [PhoneApp] = [], failure: String?
            do { found = try await tools.apps() } catch { failure = error.localizedDescription }
            guard loadToken == token else { return }
            all = found; loadError = failure; isLoading = false
        }
    }

    /// Marks an app as busy straight away, so a second click can't start the same thing twice.
    /// False when something is already being done to it.
    func begin(_ package: String) -> Bool { busy.insert(package).inserted }
    func end(_ package: String) { busy.remove(package) }
}

// MARK: What can be done with an app

extension AppModel {
    /// Callers take the connection first. The phone can change while a dialog is open,
    /// and the action must never land on a different phone.
    private func change(_ app: PhoneApp, on c: Connection, reloads: Bool = false, _ action: @escaping @Sendable (any PhoneTools, String) async throws -> Void) {
        guard let tools = c.tools, apps.begin(app.package) else { return }
        Task {
            do { try await action(tools, app.package) } catch { message = error.localizedDescription }
            apps.end(app.package)
            if reloads, isCurrent(c) { apps.reload(); refreshSpace() }
        }
    }

    func openOnPhone(_ app: PhoneApp) {
        guard let c = devices.connection else { return }
        change(app, on: c) { try await $0.open($1) }
    }

    func stop(_ app: PhoneApp) {
        guard let c = devices.connection else { return }
        change(app, on: c) { try await $0.stop($1) }
    }

    func clearData(_ app: PhoneApp) {
        guard let c = devices.connection, Prompt.confirm("Erase everything “\(app.package)” has stored?",
            detail: "The app stays on the phone, but starts again as if it was just installed. Its accounts, settings and saved files are gone. This can’t be undone.",
            button: "Erase", destructive: true) else { return }
        erase(app, on: c)
    }
    func erase(_ app: PhoneApp, on c: Connection) { change(app, on: c, reloads: true) { try await $0.clearData($1) } }

    func uninstall(_ app: PhoneApp) {
        guard let c = devices.connection, Prompt.confirm("Uninstall “\(app.package)” from the phone?",
            detail: "Everything the app stored goes with it. This can’t be undone.", button: "Uninstall", destructive: true) else { return }
        remove(app, on: c)
    }
    func remove(_ app: PhoneApp, on c: Connection) { change(app, on: c, reloads: true) { try await $0.uninstall($1) } }

    /// Copies the newest lines the phone holds from this app to the clipboard, ready to paste into a bug report or a chat.
    func copyLogs(_ app: PhoneApp) {
        copyText("Logs from \(app.package)") {
            let text = try await $0.logs(app.package)
            guard !text.isEmpty else { throw ADBError.failed("The phone holds no logs from this app. Use the app, then try again.") }
            return text
        }
    }

    /// Copies what the phone wrote down the last time this app crashed.
    func copyLastCrash(_ app: PhoneApp) {
        copyText("Last crash of \(app.package)") {
            guard let text = try await $0.lastCrash(app.package) else { throw ADBError.failed("The phone remembers no crash of this app.") }
            return text
        }
    }

    /// Shown with the transfers, so there is a word when it is copied and a Retry when there was nothing yet.
    private func copyText(_ name: String, _ fetch: @escaping @Sendable (any PhoneTools) async throws -> String) {
        guard let tools = devices.connection?.tools else { return }
        transfers.add(Transfer(name: name, kind: .logs, work: { [weak self] _ in
            let text = try await fetch(tools)
            try Task.checkCancellation()
            try await self?.copy(text)
        }))
    }

    private func copy(_ text: String) throws {
        clipboard.clearContents()
        guard clipboard.setString(text, forType: .string) else { throw ADBError.failed("The text couldn’t be copied to the clipboard.") }
    }

    /// Copies the app's APK to the Mac's Downloads folder. An app that came in parts gets a folder with all of them.
    func saveAPK(_ app: PhoneApp, in folder: URL? = nil, reveal: Bool = true) {
        guard let c = devices.connection, let tools = c.tools, apps.begin(app.package) else { return }
        Task {
            defer { apps.end(app.package) }
            do {
                let files = try await tools.apkFiles(app.package)
                let fm = FileManager.default, dir = folder ?? Self.macDownloads, single = files.count == 1
                // Copies still in the queue have claimed their names too.
                let waiting = Set(transfers.all.filter(\.isActive).compactMap(\.result).map(\.path))
                let taken = { (n: String) in
                    let path = dir.appendingPathComponent(n).path
                    return fm.fileExists(atPath: path) || waiting.contains(path)
                }
                // A package name is full of dots, and none of them begins an extension.
                var name = single ? Parse.uniqueName(app.package + ".apk", taken: taken) : app.package, n = 2
                while !single, taken(name) { name = "\(app.package) \(n)"; n += 1 }
                let place = dir.appendingPathComponent(name)
                if !single { try fm.createDirectory(at: place, withIntermediateDirectories: false) }
                let trip = Trip()
                for f in files {
                    let url = single ? place : place.appendingPathComponent(f.name)
                    download(RemoteItem(serial: c.serial, file: f), to: url, name: single ? name : f.name, trip: trip) { error in
                        // Stopped before anything arrived, the folder made for the parts would stay behind empty.
                        if error is CancellationError, !single, !self.transfers.parts(trip).contains(where: \.isActive), (try? fm.contentsOfDirectory(atPath: place.path))?.isEmpty == true {
                            try? fm.removeItem(at: place)
                        }
                        guard error == nil, f == files.last, reveal else { return }
                        let done = self.transfers.parts(trip).filter { $0.state == .done }.compactMap(\.result)
                        if !done.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(single ? done : [place]) }
                    }
                }
            } catch { message = error.localizedDescription }
        }
    }

    func pickAndInstall() {
        // The phone as it is now. It can change while the panel is open.
        guard let tools = devices.connection?.tools else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.prompt = "Install"
        panel.allowedContentTypes = [.init(filenameExtension: "apk")].compactMap { $0 }
        if panel.runModal() == .OK { installApps(panel.urls, with: tools) }
    }

    /// Installs the Android apps among these files. Returns whether there were any.
    @discardableResult
    func installApps(_ urls: [URL], with given: (any PhoneTools)? = nil) -> Bool {
        let apks = urls.filter { $0.pathExtension.lowercased() == "apk" }
        guard let tools = given ?? devices.connection?.tools, !apks.isEmpty else { return false }
        let trip = Trip()
        apks.forEach { install($0, with: tools, trip) }
        return true
    }
}
