import AppKit
import DapplegrimCore
import Observation

/// Ties the parts together and carries out what the user asks for.
@MainActor @Observable
final class AppModel {
    let devices: DeviceStore
    let browser: BrowserModel
    let transfers = TransferQueue()
    let thumbnails: ThumbnailLoader
    let preview = PreviewController()
    let updates: UpdateCheck

    private(set) var recents: [RemoteFile] = []
    private(set) var shortcuts: [String] = []
    private(set) var volumes: [String] = []
    private(set) var space: StorageSpace?
    /// Files being dragged over the folder on screen, and the folder they would land in.
    struct Drop: Equatable { let count: Int, folder: String }
    var drop: Drop?
    var message: String?
    var showGuide = false

    static let downloads = "/sdcard/Download"
    static let folders = [downloads, "/sdcard/DCIM/Camera", "/sdcard/DCIM/Screenshots", "/sdcard/Pictures/Screenshots",
                          "/sdcard/Pictures", "/sdcard/Movies", "/sdcard/Music", "/sdcard/Documents"]
    private static var macDownloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }

    private var previewRequest: UUID?
    private var isPreviewOpen = false
    /// Quick Look is open or on its way.
    var isPreviewing: Bool { isPreviewOpen || previewRequest != nil }
    @ObservationIgnored private let partials: PartialLog
    @ObservationIgnored var unlockPause = Duration.seconds(1)

    init(defaults: UserDefaults = .standard) {
        partials = PartialLog(defaults: defaults)
        devices = DeviceStore(defaults: defaults)
        browser = BrowserModel(devices: devices, defaults: defaults)
        thumbnails = ThumbnailLoader(devices: devices)
        updates = UpdateCheck(defaults: defaults)
        preview.onVisible = { [weak self] in self?.isPreviewOpen = $0 }
        devices.onChange = { [weak self] in self?.deviceChanged() }
    }

    func start() { PreviewFiles.clear(); devices.start(); updates.start() }
    func shutDown() async { updates.stop(); devices.stop(); await transfers.shutDown(); await devices.disconnect() }

    private func deviceChanged() {
        recents = []; shortcuts = []; volumes = []; space = nil; drop = nil
        thumbnails.reset()
        browser.reset()
        refreshRecents()
        guard let c = devices.connection else { return }
        removePartials(c)
        Task {
            if await waitUntilUnlocked(c) { return deviceChanged() }
            async let dirs = c.files.existing(Self.folders)
            async let vols = c.files.removableVolumes()
            let (d, v) = ((try? await dirs) ?? [], (try? await vols) ?? [])
            guard isCurrent(c) else { return }
            shortcuts = d; volumes = v
            refreshSpace()
        }
    }

    func refreshSpace() {
        guard let c = devices.connection else { return }
        Task {
            guard let found = try? await c.files.space(), isCurrent(c), found != space else { return }
            space = found
        }
    }

    /// A phone in File transfer mode shows nothing until it is unlocked. Returns whether it had to wait.
    private func waitUntilUnlocked(_ c: Connection) async -> Bool {
        var waited = false
        while isCurrent(c) {
            do { _ = try await c.files.removableVolumes(); return waited }
            catch ADBError.locked { waited = true; try? await Task.sleep(for: unlockPause) }
            catch { return false }
        }
        return false
    }

    /// Finishes the clean-up that an unplugged phone or a crash got in the way of.
    private func removePartials(_ c: Connection) {
        let left = partials.unfinished(c.serial)
        guard !left.isEmpty else { return }
        Task {
            guard (try? await c.files.recover(left)) != nil else { return }
            partials.remove(left, c.serial)
        }
    }

    func isCurrent(_ c: Connection) -> Bool { devices.connection?.serial == c.serial }

    func refresh() { refreshSpace(); thumbnails.reset(); browser.reload(); browser.refreshCount += 1 }

    func refreshRecents() {
        guard let c = devices.connection else { return }
        Task {
            guard let files = try? await c.files.recentFiles(), isCurrent(c) else { return }
            recents = files
        }
    }

    // MARK: Changing files on the phone

    /// Callers take the connection before showing a dialog. The phone can change
    /// while one is open, and the action must never land on a different phone.
    private func edit(_ c: Connection, _ action: @escaping @Sendable (Connection) async throws -> Void) {
        Task {
            do { try await action(c) } catch { message = error.localizedDescription }
            if isCurrent(c) { browser.reload(); refreshSpace() }
        }
    }

    func newFolder() {
        let dir = browser.path
        guard let c = devices.connection, let name = Prompt.text("New Folder", value: "untitled folder", button: "Create") else { return }
        edit(c) { try await $0.files.makeDirectory(in: dir, name: name) }
    }

    func rename(_ f: RemoteFile) {
        guard let c = devices.connection, let name = Prompt.text("Rename “\(f.name)”", value: f.name, button: "Rename") else { return }
        edit(c) { try await $0.files.rename(f, to: name) }
    }

    func delete(_ files: [RemoteFile]) {
        guard let c = devices.connection, !files.isEmpty else { return }
        let what = files.count == 1 ? "“\(files[0].name)”" : "\(files.count) items"
        guard Prompt.confirm("Delete \(what) from the phone?", detail: "This can’t be undone.", button: "Delete", destructive: true) else { return }
        spend(files)
        edit(c) { try await $0.files.delete(files) }
    }

    // MARK: Mac to phone

    /// Uploads to a folder, asking once if any names are already taken.
    func upload(_ urls: [URL], to dir: String) {
        guard let c = devices.connection, !urls.isEmpty else { return }
        upload(urls, to: dir, on: c)
    }

    private func upload(_ urls: [URL], to dir: String, on c: Connection) {
        Task {
            do {
                var taken = Set(try await c.files.list(dir).map { $0.name.lowercased() })
                let clashes = urls.map(\.lastPathComponent).filter { taken.contains($0.lowercased()) }
                let choice = clashes.isEmpty ? .keepBoth : await Prompt.later { Prompt.conflict(clashes) }
                // Uploads still in the queue have claimed their names too.
                let claimed = transfers.all.filter { $0.isActive && $0.destination == c.serial + dir }.map { $0.name.lowercased() }
                if choice == .keepBoth { taken.formUnion(claimed) }
                let trip = Trip()
                for p in UploadPlan.make(urls, taken: taken, choice: choice) { send(p, to: dir, c, trip) }
            } catch { message = error.localizedDescription }
        }
    }

    private func send(_ p: UploadPlan, to dir: String, _ c: Connection, _ trip: Trip) {
        let info = try? p.url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]), size = info?.fileSize ?? 0
        let copy = RemoteFile(path: Parse.join(dir, p.name), isDirectory: info?.isDirectory ?? false, size: Int64(size), modified: .now)
        let id = UUID(), partial = UnfinishedUpload(partial: ADB.partialPath(in: dir, id: id), final: Parse.join(dir, p.name)), log = partials
        transfers.add(Transfer(name: p.name, kind: .upload, size: Int64(size), destination: c.serial + dir, trip: trip, copy: p.replace ? nil : .phone(serial: c.serial, file: copy), work: { progress in
            await log.begin(partial, c.serial)
            do {
                try await c.files.push(p.url, toDirectory: dir, name: p.name, replace: p.replace, id: id, progress: progress)
            } catch { await log.end(partial, c.serial, complete: false); throw error }
            await log.end(partial, c.serial, complete: true)
        }, completion: { [weak self] error in
            guard let self, error == nil, isCurrent(c) else { return }
            thumbnails.forgetIDs(c.serial, dir)
            if browser.path == dir { browser.reload() }
            refreshSpace()
            if transfers.activeCount == 0 { refreshRecents() }
        }))
    }

    func pickAndUpload() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = true; panel.prompt = "Send"
        if panel.runModal() == .OK { upload(panel.urls, to: browser.path) }
    }

    /// Files dropped on the Dock icon or the menu bar icon.
    func quickSend(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            // A drop on the Dock icon can also start the app, which then needs a moment to find the phone.
            for _ in 0..<25 where devices.connection == nil { try? await Task.sleep(for: .milliseconds(200)) }
            guard let c = devices.connection else { message = "No phone found. If one is plugged in, unlock it and try again."; return }
            await quickSend(urls, on: c)
        }
    }

    private func quickSend(_ urls: [URL], on c: Connection) async {
        // Without USB debugging an app can only be copied, so there is nothing to ask.
        let tools = c.tools, apks = tools == nil ? [] : urls.filter { $0.pathExtension.lowercased() == "apk" }
        var files = urls
        if let tools, !apks.isEmpty {
            let title = apks.count == 1 ? "“\(apks[0].lastPathComponent)” is an Android app" : "\(apks.count) of these are Android apps"
            let detail = "Install on \(devices.current?.name ?? "the phone"), or just copy to Downloads?"
            switch await Prompt.later({ Prompt.choose(title, detail: detail, buttons: ["Install", "Copy", "Cancel"]) }) {
            case 0: files.removeAll(where: apks.contains); let trip = Trip(); apks.forEach { install($0, with: tools, trip) }
            case 1: break
            default: return
            }
        }
        if !files.isEmpty { upload(files, to: Self.downloads, on: c) }
    }

    private func install(_ apk: URL, with tools: any PhoneTools, _ trip: Trip) {
        transfers.add(Transfer(name: apk.lastPathComponent, kind: .install, trip: trip, work: { _ in try await tools.install(apk: apk) }))
    }

    // MARK: Phone to Mac

    func download(_ item: RemoteItem, to url: URL, kind: Transfer.Kind = .download, trip: Trip? = nil, completion: @escaping (Error?) -> Void = { _ in }) {
        // Finder may still ask for the rest of a drag that was called off.
        if trip?.isStopped == true { completion(CancellationError()); return }
        guard let phone = devices.reach(item.serial)?.files else { completion(ADBError.adbNotFound); return }
        transfers.add(Transfer(name: item.file.name, kind: kind, result: url, size: item.file.isDirectory ? 0 : item.file.size, trip: trip, copy: kind == .download ? .mac(url) : nil, work: { progress in
            try await phone.pull(item.file.path, to: url, progress: progress)
        }, completion: completion))
    }

    func saveToDownloads(_ files: [RemoteFile]) {
        save(files.compactMap(browser.item), in: Self.macDownloads, reveal: true)
        spend(files)
    }

    /// The selection has been dealt with, if that is what these files are.
    func spend(_ files: [RemoteFile]) {
        if !files.isEmpty, Set(files.map(\.path)) == browser.selection { browser.isSpent = true }
    }

    /// Takes back what a stopped trip had already copied: to the Trash on the Mac, for good on the phone.
    func removeCopies(_ trip: Trip) {
        var onMac: [URL] = [], onPhone: [String: [RemoteFile]] = [:]
        for t in transfers.parts(trip) where t.state == .done {
            switch t.copy { case .mac(let url): onMac.append(url); case .phone(let serial, let file): onPhone[serial, default: []].append(file); case nil: break }
        }
        let count = onPhone.values.reduce(0) { $0 + $1.count }
        if count > 0 {
            guard Prompt.confirm(count == 1 ? "Delete the copy on the phone?" : "Delete these \(count) copies from the phone?",
                                 detail: "The originals stay on your Mac. This can’t be undone.", button: "Delete", destructive: true) else { return }
        }
        remove(onMac, onPhone, of: trip)
    }

    func remove(_ onMac: [URL], _ onPhone: [String: [RemoteFile]], of trip: Trip) {
        transfers.remove(trip)
        for url in onMac where FileManager.default.fileExists(atPath: url.path) {
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch { message = error.localizedDescription }
        }
        for (serial, files) in onPhone {
            guard devices.all.contains(where: { $0.serial == serial && $0.state == .ready }), let c = devices.reach(serial) else {
                message = "The phone isn’t connected, so the copies are still on it."; continue
            }
            edit(c) { try await $0.files.delete(files) }
        }
    }

    func chooseAndSave(_ files: [RemoteFile]) {
        let items = files.compactMap(browser.item)
        guard !items.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.prompt = "Save Here"; panel.directoryURL = Self.macDownloads
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        save(items, in: dir, reveal: false)
        spend(files)
    }

    private func save(_ items: [RemoteItem], in dir: URL, reveal: Bool) {
        // Copies still in the queue have claimed their names too.
        var used = Set(transfers.all.filter(\.isActive).compactMap(\.result)
            .filter { $0.deletingLastPathComponent().path == dir.path }.map { $0.lastPathComponent.lowercased() })
        let trip = Trip()
        for item in items {
            let name = Parse.uniqueName(item.file.name) {
                used.contains($0.lowercased()) || FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
            }
            used.insert(name.lowercased())
            let url = dir.appendingPathComponent(name), isLast = item == items.last
            download(item, to: url, trip: trip) { [weak self] error in
                guard error == nil, isLast, reveal, let self else { return }
                NSWorkspace.shared.activateFileViewerSelecting(transfers.parts(trip).filter { $0.state == .done }.compactMap(\.result))
            }
        }
    }

    /// Saves a picture of the phone's screen to the Mac's Downloads folder.
    func takeScreenshot(in folder: URL? = nil, reveal: Bool = true) {
        guard let tools = devices.connection?.tools else { return }
        let dir = folder ?? Self.macDownloads
        let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                                                 locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        // A screenshot still on its way has claimed its name too.
        let name = Parse.uniqueName("Phone Screenshot \(stamp).png") { n in
            let url = dir.appendingPathComponent(n)
            return FileManager.default.fileExists(atPath: url.path) || transfers.all.contains { $0.isActive && $0.result == url }
        }
        let url = dir.appendingPathComponent(name)
        transfers.add(Transfer(name: name, kind: .screenshot, result: url, work: { _ in
            try await tools.screenshot().write(to: url, options: .atomic)
        }, completion: { error in
            if error == nil, reveal { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }))
    }

    // MARK: Opening and previewing

    /// The file a double-click left alone. The window says so for a moment.
    var unopened: RemoteFile?

    /// A double-click is easily a slip, so it only opens what there is something to look at in.
    /// Copying a large app off the phone, only to launch something else, would be a nasty surprise.
    func openFromClick(_ f: RemoteFile) {
        switch f.kind {
        case .folder, .image, .video, .audio, .document: unopened = nil; open(f)
        case .app, .archive, .other: unopened = f
        }
    }

    func open(_ f: RemoteFile) {
        if f.isDirectory { browser.go(f.path) } else { fetchCopy(f) { if let url = $0 { NSWorkspace.shared.open(url) } } }
    }

    func togglePreview() {
        if preview.isVisible { preview.close(); return }
        // Pressing Space again while a preview is loading calls it off.
        if previewRequest != nil {
            previewRequest = nil
            transfers.all.filter { $0.kind == .open && $0.isActive }.forEach(transfers.cancel)
            return
        }
        let files = Array(browser.selected.filter { !$0.isDirectory }.prefix(20))
        guard !files.isEmpty else { return }
        let request = UUID()
        previewRequest = request
        var ready: [String: URL] = [:], finished = 0
        let trip = Trip()
        for f in files {
            fetchCopy(f, trip) { [weak self] url in
                guard let self, previewRequest == request else { return }
                ready[f.path] = url
                finished += 1
                guard finished == files.count else { return }
                previewRequest = nil
                if !ready.isEmpty { preview.show(files.compactMap { ready[$0.path] }) }
            }
        }
    }

    /// Copies a file to a temporary place on the Mac, reusing an earlier copy.
    private func fetchCopy(_ f: RemoteFile, _ trip: Trip? = nil, then: @escaping (URL?) -> Void) {
        guard let item = browser.item(f) else { then(nil); return }
        do {
            let url = try PreviewFiles.url(for: item)
            if FileManager.default.fileExists(atPath: url.path) { then(url); return }
            download(item, to: url, kind: .open, trip: trip) { [weak self] error in
                if case ADBError.alreadyExists? = error as? ADBError { then(url); return }
                if let error { if !(error is CancellationError) { self?.message = error.localizedDescription }; then(nil); return }
                // Read-only, because edits to this copy would never reach the phone.
                try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
                then(url)
            }
        } catch { message = error.localizedDescription; then(nil) }
    }

    // MARK: adb setup

    func installADB() {
        Task { do { try await devices.installADB() } catch { message = error.localizedDescription } }
    }

    func chooseADB() {
        let panel = NSOpenPanel()
        panel.message = "Choose the adb file inside Android platform-tools."
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try devices.useADB(at: url) } catch { message = error.localizedDescription }
    }
}
