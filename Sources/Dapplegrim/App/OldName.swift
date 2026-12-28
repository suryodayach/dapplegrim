import Foundation

/// Dapplegrim was called Droidferry up to 0.1.3. The first launch under the new name brings over
/// the settings and the copy of adb that Droidferry downloaded, so nobody has to set up again.
enum OldName {
    static let domain = "org.droidferry.Droidferry"
    private static let done = "broughtOverDroidferry"

    static func bringOver(from old: String = domain, to defaults: UserDefaults = .standard,
                          support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) {
        guard !defaults.bool(forKey: done) else { return }
        for (key, value) in defaults.persistentDomain(forName: old) ?? [:] where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        let fm = FileManager.default
        let from = support.appendingPathComponent("Droidferry"), to = support.appendingPathComponent("Dapplegrim")
        if fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) { try? fm.moveItem(at: from, to: to) }
        defaults.set(true, forKey: done)
    }
}
