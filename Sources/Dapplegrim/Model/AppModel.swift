import AppKit
import DapplegrimCore
import Observation

/// Ties the parts together and carries out what the user asks for.
@MainActor @Observable
final class AppModel {
    let devices: DeviceStore
    let browser: BrowserModel
    let apps: AppsModel
    let mirror = MirrorModel()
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
    static var macDownloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }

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
        apps = AppsModel(devices: devices, defaults: defaults)
        thumbnails = ThumbnailLoader(devices: devices)
        updates = UpdateCheck(defaults: defaults)
        preview.onVisible = { [weak self] open in
            self?.isPreviewOpen = open
            // Closed while a file was still on its way: it must not open the panel again when it arrives.
            if !open { self?.following?.cancel(); self?.dropPreview() }
        }
        devices.isBusy = { [weak self] in (self?.transfers.activeCount ?? 0) > 0 }
        browser.onSelect = { [weak self] in self?.followSelection() }
        present = { [weak self] in self?.preview.show($0) }
        devices.onChange = { [weak self] in self?.deviceChanged() }
    }

    func start() { PreviewFiles.clear(); devices.start(); updates.start() }
    func shutDown() async { updates.stop(); devices.stop(); mirror.stop(); await transfers.shutDown(); await devices.disconnect() }

    /// Quitting waits for copies to stop and tidy up, but not for a phone that has stopped answering.
    /// What that leaves on the phone is removed the next time it is connected.
    func shutDown(within limit: Duration) async {
        var isOver = false
        await withCheckedContinuation { (waiting: CheckedContinuation<Void, Never>) in
            let finish = { @MainActor in if !isOver { isOver = true; waiting.resume() } }
            Task { await self.shutDown(); finish() }
            Task { try? await Task.sleep(for: limit); finish() }
        }
    }

    private func deviceChanged() {
        recents = []; shortcuts = []; volumes = []; space = nil; drop = nil; moving = nil
        thumbnails.reset()
        browser.reset()
        apps.reset()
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

    func refresh() {
        refreshSpace()
        if apps.isShowing { apps.reload(); return }
        thumbnails.reset(); browser.reload(); browser.refreshCount += 1
    }

    /// The app is in front again. A photo may have been taken or a download finished meanwhile.
    func lookAgain() {
        guard let c = devices.connection, !browser.isLoading, !apps.isLoading else { return }
        refreshSpace()
        if apps.isShowing { apps.reload() } else { thumbnails.forgetIDs(c.serial, browser.path); browser.reload() }
    }

    /// Opens a folder, leaving the Apps page if that is what was showing.
    func show(_ path: String) { apps.isShowing = false; browser.go(path) }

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

    // MARK: Moving files on the phone

    /// Files picked to be moved, until the folder they should go to is open.
    struct Moving: Equatable { let serial: String, files: [RemoteFile], from: String }
    private(set) var moving: Moving?

    func startMoving(_ files: [RemoteFile]) {
        guard let c = devices.connection, !files.isEmpty else { return }
        moving = Moving(serial: c.serial, files: files, from: browser.path)
        spend(files)
    }
    func cancelMoving() { moving = nil }

    /// Whether these files could go into this folder: not where they already are, and no folder into itself.
    func canMove(_ files: [RemoteFile], to dir: String) -> Bool {
        !files.isEmpty && !files.contains { f in
            (f.path as NSString).deletingLastPathComponent == dir || (f.isDirectory && (dir == f.path || dir.hasPrefix(f.path + "/")))
        }
    }
    var canMoveHere: Bool { moving.map { $0.serial == devices.connection?.serial && canMove($0.files, to: browser.path) } ?? false }

    func moveHere() {
        guard let m = moving, canMoveHere else { return }
        moving = nil
        move(m.files, to: browser.path, on: m.serial)
    }

    /// Also what dragging files onto a folder in the window does. Only on the phone the files were picked on:
    /// another one that has taken its place may have files of the same name.
    func move(_ files: [RemoteFile], to dir: String, on serial: String) {
        guard let c = devices.connection, c.serial == serial, canMove(files, to: dir) else { return }
        for d in Set(files.map { ($0.path as NSString).deletingLastPathComponent } + [dir]) { thumbnails.forgetIDs(c.serial, d) }
        spend(files)
        // Some may have moved before one failed, so the folder is listed again either way.
        edit(c) { try await $0.files.move(files, to: dir) }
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
        let serial = c.serial, log = partials
        transfers.add(Transfer(name: p.name, kind: .upload, size: Int64(size), destination: serial + dir, trip: trip, copy: p.replace ? nil : .phone(serial: serial, file: copy), work: { [weak self] progress in
            let phone = try await Self.files(of: self, serial)
            // A new name each time: after a replug, the clean-up may still be removing what the last try left.
            let id = UUID(), partial = UnfinishedUpload(partial: ADB.partialPath(in: dir, id: id), final: Parse.join(dir, p.name))
            await log.begin(partial, serial)
            do {
                try await phone.push(p.url, toDirectory: dir, name: p.name, replace: p.replace, id: id, progress: progress)
            } catch { await log.end(partial, serial, complete: false); throw error }
            await log.end(partial, serial, complete: true)
        }, completion: { [weak self] error in
            guard let self, error == nil else { return }
            thumbnails.forgetIDs(serial, dir)
            arrived(in: dir, on: serial, isLast: !transfers.parts(trip).contains(where: \.isActive))
        }))
    }

    /// The way to a phone as it is now. A transfer asks when it starts, not when it was queued,
    /// so that Retry works after the phone was unplugged and plugged back in.
    private nonisolated static func files(of model: AppModel?, _ serial: String) async throws -> any PhoneFiles {
        guard let phone = await model?.connected(serial)?.files else { throw ADBError.failed("The phone isn’t connected. Plug it in and try again.") }
        return phone
    }
    private func connected(_ serial: String) -> Connection? {
        devices.all.contains { $0.serial == serial && $0.state == .ready } ? devices.reach(serial) : nil
    }

    /// Folders that files have arrived in since they were last listed.
    @ObservationIgnored private var arrivals: Set<String> = []
    @ObservationIgnored private var showingArrivals: Task<Void, Never>?
    @ObservationIgnored var arrivalPause = Duration.seconds(1)

    /// Shows what was just sent. Listing the folder after each of 500 photos would compete
    /// with the copy for the cable, so that happens once a second at most, and once at the end.
    private func arrived(in dir: String, on serial: String, isLast: Bool) {
        arrivals.insert(serial + dir)
        if isLast { showingArrivals?.cancel(); showingArrivals = nil; showArrivals() }
        else if showingArrivals == nil {
            showingArrivals = Task { [weak self, arrivalPause] in
                try? await Task.sleep(for: arrivalPause)
                guard let self, !Task.isCancelled else { return }
                showingArrivals = nil; showArrivals()
            }
        }
    }
    private func showArrivals() {
        defer { arrivals = [] }
        guard let c = devices.connection else { return }
        if arrivals.contains(c.serial + browser.path) { browser.reload() }
        if arrivals.contains(where: { $0.hasPrefix(c.serial) }) { refreshSpace() }
        if transfers.activeCount == 0 { refreshRecents() }
    }

    /// Whether the Mac's clipboard holds something that can be sent: files copied in Finder, or a picture.
    var canPaste: Bool {
        devices.connection != nil && !apps.isShowing && (!clipboard.fileURLs.isEmpty || clipboard.canReadItem(withDataConformingToTypes: [NSPasteboard.PasteboardType.png.rawValue, NSPasteboard.PasteboardType.tiff.rawValue]))
    }

    /// Sends what is on the Mac's clipboard to the open folder. A picture, such as a screenshot, becomes a PNG file.
    func paste() {
        guard canPaste else { return }
        let urls = clipboard.fileURLs
        if !urls.isEmpty { upload(urls, to: browser.path); return }
        let tiff = clipboard.data(forType: .tiff).flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        guard let png = clipboard.data(forType: .png) ?? tiff else { return }
        do {
            let url = try PreviewFiles.folder(.pasted).appendingPathComponent("Pasted Image \(Self.stamp()).png")
            try png.write(to: url)
            upload([url], to: browser.path)
        } catch { message = error.localizedDescription }
    }

    func pickAndUpload() {
        // The phone and the folder as they are now. Either can change while the panel is open.
        guard let c = devices.connection else { return }
        let dir = browser.path, panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = true; panel.prompt = "Send"
        if panel.runModal() == .OK, !panel.urls.isEmpty { upload(panel.urls, to: dir, on: c) }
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

    func install(_ apk: URL, with tools: any PhoneTools, _ trip: Trip) {
        let serial = devices.connection?.serial
        transfers.add(Transfer(name: apk.lastPathComponent, kind: .install, trip: trip, work: { _ in try await tools.install(apk: apk) }, completion: { [weak self] error in
            guard let self, error == nil, apps.isShowing, devices.connection?.serial == serial else { return }
            apps.reload(); refreshSpace()
        }))
    }

    // MARK: Phone to Mac

    func download(_ item: RemoteItem, to url: URL, name: String? = nil, kind: Transfer.Kind = .download, trip: Trip? = nil, completion: @escaping (Error?) -> Void = { _ in }) {
        // Finder may still ask for the rest of a drag that was called off.
        if trip?.isStopped == true { completion(CancellationError()); return }
        transfers.add(Transfer(name: name ?? item.file.name, kind: kind, result: url, size: item.file.isDirectory ? 0 : item.file.size, trip: trip, copy: kind == .download ? .mac(url) : nil, work: { [weak self] progress in
            try await Self.files(of: self, item.serial).pull(item.file.path, to: url, progress: progress)
            Self.quarantine(url)
        }, completion: completion))
    }

    /// Marks what came off the phone the way a browser marks a download, so macOS checks
    /// an app, installer or disk image before it opens. Photos and documents open as before.
    nonisolated static func quarantine(_ url: URL) {
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload, kLSQuarantineAgentNameKey as String: "Dapplegrim"]
        var all = [url]
        if let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) { all += inside.compactMap { $0 as? URL } }
        for var item in all { try? item.setResourceValues(values) }
    }

    /// Puts files from the phone on the Mac's clipboard, to paste in Finder or anywhere else.
    /// They are fetched first, because whatever they are pasted into won't wait for them.
    func copyToClipboard(_ files: [RemoteFile]) {
        let items = files.compactMap(browser.item)
        guard !items.isEmpty else { return }
        let trip = Trip()
        var ready = [URL?](repeating: nil, count: items.count)
        for (i, item) in items.enumerated() {
            // A folder looks the same from outside when something in it changes, so an earlier copy of one is never reused.
            guard let url = try? item.file.isDirectory ? PreviewFiles.folder(.clipboard).appendingPathComponent(item.file.name) : PreviewFiles.url(for: item, use: .clipboard) else { continue }
            transfers.add(Transfer(name: item.file.name, kind: .copy, size: item.file.isDirectory ? 0 : item.file.size, trip: trip, work: { [weak self] progress in
                // The same version copied a moment ago is still there.
                if FileManager.default.fileExists(atPath: url.path) { return }
                try await Self.files(of: self, item.serial).pull(item.file.path, to: url, progress: progress)
                Self.quarantine(url)
            }, completion: { [weak self] error in
                guard let self, error == nil else { return }
                ready[i] = url
                // All or nothing: half of what was asked for would be a surprise when pasted.
                let urls = ready.compactMap { $0 }
                guard urls.count == items.count else { return }
                clipboard.clearContents()
                clipboard.writeObjects(urls as [NSURL])
            }))
        }
        spend(files)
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

    // MARK: Screenshots

    /// The newest picture of the phone's screen. Kept so that it can still become a file.
    struct Screenshot {
        /// The transfer that took it.
        let id: UUID
        let fileName: String
        let png: Data
        var saved: URL?
    }
    private(set) var screenshot: Screenshot?
    /// Where screenshots are copied to. Tests use one of their own.
    @ObservationIgnored var clipboard = NSPasteboard.general

    /// Copies a picture of the phone's screen to the clipboard, ready to paste. `then` hears how it went.
    func takeScreenshot(then: @escaping (Error?) -> Void = { _ in }) {
        guard let tools = devices.connection?.tools else { return }
        let id = UUID(), fileName = "Phone Screenshot \(Self.stamp()).png"
        transfers.add(Transfer(id: id, name: "Phone screenshot", kind: .screenshot, work: { [weak self] _ in
            let png = try await tools.screenshot()
            try Task.checkCancellation()
            try await self?.copy(Screenshot(id: id, fileName: fileName, png: png))
        }, completion: then))
    }

    // MARK: Mirroring

    /// Brings the mirror window to the front. The app's delegate, which owns the windows, sets this.
    @ObservationIgnored var openMirror: () -> Void = {}

    /// Shows the phone's screen in a window. The first time, the helper that sends it has to be fetched.
    func mirrorPhone() {
        guard let c = devices.connection, let tools = c.tools else { return }
        let name = devices.current?.name ?? "Phone"
        if MirrorHelper.isInstalled { mirror.start(tools, serial: c.serial, name: name, helper: MirrorHelper.installed); openMirror(); return }
        guard Prompt.confirm("Mirroring needs a small helper", detail: """
            Dapplegrim downloads the server of scrcpy \(MirrorHelper.version), an open-source project, from its page on GitHub (under 1 MB), and keeps it only if it is exactly the file they published.

            It runs on the phone while the mirror window is open. Nothing is installed there.
            """, button: "Download") else { return }
        Task {
            do { try await MirrorHelper.install() } catch { message = error.localizedDescription; return }
            guard isCurrent(c) else { return }
            mirror.start(tools, serial: c.serial, name: name, helper: MirrorHelper.installed); openMirror()
        }
    }

    /// Now, as macOS writes it in the names of its own screenshots.
    static func stamp() -> String {
        Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                                     locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }

    private func copy(_ shot: Screenshot) throws {
        clipboard.clearContents()
        guard clipboard.setData(shot.png, forType: .png) else { throw ADBError.failed("The screenshot couldn’t be copied to the clipboard.") }
        screenshot = shot
    }

    /// Whether this transfer took the screenshot that can still be saved.
    func tookScreenshot(_ t: Transfer) -> Bool { t.kind == .screenshot && t.state == .done && t.id == screenshot?.id }

    /// For anyone who wanted a file: also puts the copied screenshot in the Mac's Downloads folder.
    func saveScreenshot(in folder: URL? = nil, reveal: Bool = true) {
        guard var shot = screenshot else { return }
        if shot.saved.map({ !FileManager.default.fileExists(atPath: $0.path) }) ?? true {
            let dir = folder ?? Self.macDownloads
            // Two taken within the same second must not land on one file.
            let name = Parse.uniqueName(shot.fileName) { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
            let url = dir.appendingPathComponent(name)
            do { try shot.png.write(to: url, options: .atomic) } catch { message = error.localizedDescription; return }
            shot.saved = url
            screenshot = shot
        }
        if reveal, let url = shot.saved { NSWorkspace.shared.activateFileViewerSelecting([url]) }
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
        if previewRequest != nil { dropPreview(); return }
        let files = Array(browser.selected.filter { !$0.isDirectory }.prefix(20))
        guard !files.isEmpty else { return }
        showPreview(of: files)
    }

    /// Puts the files in the Quick Look panel once copies of all of them are on the Mac.
    @ObservationIgnored var present: ([URL]) -> Void = { _ in }
    /// The copies being fetched for the panel. A file that is being opened is not among them, and is left alone.
    @ObservationIgnored private var previewTrip: Trip?

    /// Calls off a preview that is still on its way.
    private func dropPreview() {
        previewRequest = nil
        if let trip = previewTrip { transfers.parts(trip).filter(\.isActive).forEach(transfers.cancel) }
        previewTrip = nil
    }

    private func showPreview(of files: [RemoteFile]) {
        dropPreview()
        let request = UUID(), trip = Trip()
        previewRequest = request; previewTrip = trip
        var ready: [String: URL] = [:], finished = 0
        for f in files {
            fetchCopy(f, trip) { [weak self] url in
                guard let self, previewRequest == request else { return }
                ready[f.path] = url
                finished += 1
                guard finished == files.count else { return }
                previewRequest = nil
                if !ready.isEmpty { present(files.compactMap { ready[$0.path] }) }
            }
        }
    }

    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored var followPause = Duration.milliseconds(150)

    /// With Quick Look open, the arrow keys move through the folder and the panel shows the file they land on.
    /// It waits a moment first, so that holding a key down doesn't fetch every file on the way.
    private func followSelection() {
        following?.cancel()
        guard isPreviewOpen else { return }
        // What was on its way is for a file that is no longer the one picked.
        dropPreview()
        guard browser.selection.count == 1 else { return }
        following = Task { [weak self, followPause] in
            try? await Task.sleep(for: followPause)
            guard let self, !Task.isCancelled, isPreviewOpen, let f = browser.selected.first, browser.selection.count == 1, !f.isDirectory else { return }
            showPreview(of: [f])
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
        Task { do { try await devices.useADB(at: url) } catch { message = error.localizedDescription } }
    }
}
