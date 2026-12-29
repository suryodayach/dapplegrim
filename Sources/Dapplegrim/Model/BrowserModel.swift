import DapplegrimCore
import Foundation
import Observation

/// A phone file with everything needed to fetch it later, even if the user
/// has since switched phones or folders.
struct RemoteItem: Hashable, Sendable {
    let serial: String
    let file: RemoteFile
}

/// The folder on screen: its contents, selection and how it is displayed.
@MainActor @Observable
final class BrowserModel {
    enum ViewMode: String { case list, grid }
    static let home = "/sdcard"

    private(set) var path = home
    private(set) var history: [String] = []
    private(set) var isLoading = false
    private(set) var loadError: String?
    /// The visible files, sorted and grouped.
    private(set) var sections: [FileSection] = []
    var selection: Set<String> = [] { didSet { if selection != oldValue { isSpent = false; onSelect() } } }
    @ObservationIgnored var onSelect: () -> Void = {}
    /// Something has just been done with the selected files. They stay marked, but faintly, until clicked again.
    var isSpent = false
    /// Goes up when the user asks to refresh, so failed thumbnails are tried again.
    var refreshCount = 0

    /// The filter field is open in the header.
    var isSearching = false
    var showHidden = false { didSet { arrange() } }
    var filter = "" { didSet { if filter != oldValue { arrange() } } }
    var arrangement: Arrangement { didSet { if arrangement != oldValue { save(); arrange() } } }
    var viewMode: ViewMode { didSet { save() } }
    var iconSize: Double { didSet { save() } }

    private var files: [RemoteFile] = []
    @ObservationIgnored private var loadToken = UUID()
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private let devices: DeviceStore
    @ObservationIgnored private let defaults: UserDefaults

    init(devices: DeviceStore, defaults: UserDefaults = .standard) {
        self.devices = devices
        self.defaults = defaults
        arrangement = Arrangement(
            sort: defaults.string(forKey: "sort").flatMap(Arrangement.Sort.init) ?? .name,
            ascending: defaults.object(forKey: "ascending") as? Bool ?? true,
            group: defaults.string(forKey: "group").flatMap(Arrangement.Group.init) ?? .none)
        viewMode = defaults.string(forKey: "viewMode").flatMap(ViewMode.init) ?? .list
        let size = defaults.double(forKey: "iconSize")
        iconSize = size == 0 ? 120 : min(max(size, Self.iconSizes.lowerBound), Self.iconSizes.upperBound)
    }

    static let iconSizes = 80.0...240
    func resizeIcons(by change: Double) { iconSize = min(max(iconSize + change, Self.iconSizes.lowerBound), Self.iconSizes.upperBound) }

    private func save() {
        defaults.set(arrangement.sort.rawValue, forKey: "sort")
        defaults.set(arrangement.ascending, forKey: "ascending")
        defaults.set(arrangement.group.rawValue, forKey: "group")
        defaults.set(viewMode.rawValue, forKey: "viewMode")
        defaults.set(iconSize, forKey: "iconSize")
    }

    private func arrange() {
        let visible = files.filter { (showHidden || !$0.name.hasPrefix(".")) && (filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)) }
        sections = arrangement.sections(visible)
        // Never act on something that is no longer on screen.
        let wasSpent = isSpent
        selection.formIntersection(visible.map(\.path))
        isSpent = wasSpent && !selection.isEmpty
    }

    // MARK: Contents

    var visibleCount: Int { sections.reduce(0) { $0 + $1.files.count } }
    var selected: [RemoteFile] { selection.isEmpty ? [] : sections.flatMap(\.files).filter { selection.contains($0.path) } }
    func item(_ f: RemoteFile) -> RemoteItem? { devices.connection.map { RemoteItem(serial: $0.serial, file: f) } }

    // MARK: Navigation

    /// Internal storage, or the SD card the current folder is on.
    var root: String {
        guard path.hasPrefix("/storage/") else { return Self.home }
        return "/" + path.split(separator: "/").prefix(2).joined(separator: "/")
    }
    /// The open folder’s name, as shown to people.
    var title: String { path == root ? (root == Self.home ? "All files" : "SD Card") : (path as NSString).lastPathComponent }
    var parent: String? { path == root ? nil : (path as NSString).deletingLastPathComponent }

    func go(_ to: String) {
        guard to != path else { return }
        history.append(path)
        show(to)
    }

    func back() { if let last = history.popLast() { show(last) } }
    func up() { if let parent { go(parent) } }
    func reset() { history = []; show(Self.home) }

    private func show(_ to: String) {
        path = to
        files = []; selection = []; filter = ""; isSearching = false
        arrange()
        reload()
    }

    /// Refreshes in place, keeping what is on screen until the new list arrives.
    func reload() {
        let token = UUID()
        loadToken = token
        loadError = nil
        // The listing this one replaces would only hold up the cable.
        loading?.cancel()
        guard let c = devices.connection else { isLoading = false; files = []; arrange(); return }
        isLoading = true
        let here = path
        loading = Task {
            var found: [RemoteFile] = [], failure: String?
            do { found = try await c.files.list(here) } catch { failure = error.localizedDescription }
            guard loadToken == token else { return }
            files = found; loadError = failure; isLoading = false
            arrange()
        }
    }
}
