import AppKit
import Observation

/// Asks GitHub about once a day whether there is a newer version. It only tells the user, and never installs anything.
@MainActor @Observable
final class UpdateCheck {
    /// A newer version that the user hasn't put off.
    private(set) var available: String?

    static let page = URL(string: "https://github.com/suryodayach/dapplegrim/releases/latest")!
    private nonisolated static let source = URL(string: "https://api.github.com/repos/suryodayach/dapplegrim/releases/latest")!
    private static let day: TimeInterval = 24 * 60 * 60

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let current: String?
    @ObservationIgnored private let fetch: () async throws -> String
    @ObservationIgnored private var checking: Task<Void, Never>?

    /// Without a version of its own, as in the tests, the app never asks.
    init(defaults: UserDefaults = .standard, current: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         fetch: @escaping () async throws -> String = UpdateCheck.newestOnGitHub) {
        self.defaults = defaults; self.current = current; self.fetch = fetch
        refresh()
    }

    func start() {
        guard current != nil, checking == nil else { return }
        checking = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkIfDue()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }
    func stop() { checking?.cancel(); checking = nil }

    func checkIfDue(now: Date = .now) async {
        // A date in the future means the clock was changed, so it says nothing.
        if let last = defaults.object(forKey: "lastUpdateCheck") as? Date, last <= now, now.timeIntervalSince(last) < Self.day { return }
        // Being offline is nothing to bother anyone with. It tries again in an hour.
        _ = try? await check(now: now)
    }

    /// Returns the newer version, if there is one, even when it was put off before.
    @discardableResult
    func check(now: Date = .now) async throws -> String? {
        let newest = try await fetch()
        defaults.set(now, forKey: "lastUpdateCheck")
        defaults.set(newest, forKey: "newestVersion")
        refresh()
        return current.flatMap { Self.isNewer(newest, than: $0) ? newest : nil }
    }

    /// "Not now" lasts until the version after this one.
    func putOff() {
        defaults.set(available, forKey: "skippedVersion")
        refresh()
    }

    private func refresh() {
        guard let current, let newest = defaults.string(forKey: "newestVersion"), Self.isNewer(newest, than: current),
              newest != defaults.string(forKey: "skippedVersion") else { available = nil; return }
        available = newest
    }

    /// The menu command, which always gets an answer.
    func checkNow() {
        Task {
            do {
                if let newer = try await check() {
                    if Prompt.choose("Dapplegrim \(newer) is available", detail: "You have \(current ?? "an older version").", buttons: ["See What’s New", "Not Now"]) == 0 { open() }
                } else {
                    _ = Prompt.choose("Dapplegrim is up to date", detail: current.map { "Version \($0) is the newest." } ?? "", buttons: ["OK"])
                }
            } catch {
                _ = Prompt.choose("Couldn’t check for updates", detail: error.localizedDescription, buttons: ["OK"])
            }
        }
    }

    func open() { NSWorkspace.shared.open(Self.page) }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }

    /// "v0.2.0" becomes "0.2.0". Anything that isn't a plain version is refused.
    nonisolated static func version(fromTag tag: String) throws -> String {
        let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard v.wholeMatch(of: #/[0-9]{1,5}(\.[0-9]{1,5}){1,3}/#) != nil else { throw URLError(.cannotParseResponse) }
        return v
    }

    nonisolated static func newestOnGitHub() async throws -> String {
        struct Release: Decodable { let tag_name: String }
        let request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try version(fromTag: JSONDecoder().decode(Release.self, from: data).tag_name)
    }
}
