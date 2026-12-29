import Foundation

/// An app someone installed on the phone. Android tells adb the package name, not the name under the icon.
public struct PhoneApp: Identifiable, Hashable, Sendable {
    public let package: String
    public let version: String?
    /// When it was installed or last updated.
    public let updated: Date?
    public var id: String { package }
    public init(package: String, version: String? = nil, updated: Date? = nil) {
        self.package = package; self.version = version; self.updated = updated
    }
}

extension ADB {
    /// The apps someone installed, without the ones the phone came with.
    public func apps(_ serial: String) async throws -> [PhoneApp] {
        // One dump for every app is far quicker than asking about each. The marker shows the names all arrived.
        let r = try await shell(serial, """
        echo "ZONE $(getprop persist.sys.timezone) $(date +%z)"; pm list packages -3 && echo \(Parse.endMarker)0 && dumpsys package packages | grep -E '^  Package \\[|^ +(versionName|lastUpdateTime)='; true
        """, timeout: 60)
        guard let apps = Parse.apps(r.stdout) else { throw r.status == 0 && r.stderr.isEmpty ? .failed("The phone didn’t list its apps.") : Self.error(r) }
        return apps
    }

    /// The files an app is made of: one APK, or several for an app that came in parts.
    public func apkFiles(_ serial: String, package: String) async throws -> [RemoteFile] {
        let p = try Self.package(package)
        let files = Parse.stat(try await check(serial, "for f in $(pm path \(p) | cut -d: -f2); do stat -c '%f %s %Y %n' \"$f\"; done"))
        guard !files.isEmpty else { throw ADBError.failed("“\(package)” isn’t installed any more.") }
        return files
    }

    /// Brings the app to the front on the phone, as a tap on its icon would.
    public func open(_ serial: String, package: String) async throws {
        let p = try Self.package(package)
        // The usual trick for this, `monkey`, also switches the phone's auto-rotate on. Asking which screen the icon opens doesn't.
        let found = try await shell(serial, "cmd package resolve-activity --brief -c android.intent.category.LAUNCHER \(p)")
        guard found.status == 0, !found.stdout.contains("No activity found"),
              let screen = Parse.lines(found.stdout).last?.trimmingCharacters(in: .whitespacesAndNewlines),
              screen.wholeMatch(of: #/[A-Za-z0-9_.]+\/[A-Za-z0-9_.$]+/#) != nil, screen.hasPrefix(p + "/") else {
            throw found.status == 0 ? ADBError.failed("“\(package)” has no screen to open.") : Self.error(found)
        }
        let r = try await shell(serial, "am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n \(Parse.quote(screen))")
        guard r.status == 0, !r.stdout.contains("Error") else { throw Self.error(r) }
    }

    public func stop(_ serial: String, package: String) async throws {
        try await check(serial, "am force-stop \(try Self.package(package))")
    }

    /// Removes everything the app stored. The app itself stays.
    public func clearData(_ serial: String, package: String) async throws {
        try await succeed(serial, "pm clear \(try Self.package(package))")
    }

    public func uninstall(_ serial: String, package: String) async throws {
        try await succeed(serial, "pm uninstall \(try Self.package(package))", timeout: 120)
    }

    /// `pm` says how it went in words, and older phones exit with 0 either way.
    private func succeed(_ serial: String, _ script: String, timeout: TimeInterval = 60) async throws {
        let r = try await shell(serial, script, timeout: timeout)
        guard r.status == 0, r.stdout.contains("Success") else { throw Self.error(r) }
    }

    /// A package name goes into the phone's shell as it is, so it must be nothing but a package name.
    private static func package(_ name: String) throws -> String {
        guard Parse.isPackageName(name) else { throw ADBError.invalidName(name) }
        return name
    }
}

extension Parse {
    /// Parses the phone's time zone, `pm list packages`, the end marker, then the matching lines of `dumpsys package packages`.
    /// Nil when the marker is missing, because part of a list must not pass for all the apps.
    /// Dates are as the phone's clock shows them. Without a zone from the phone they are read in `timeZone`.
    static func apps(_ output: String, timeZone: TimeZone = .current) -> [PhoneApp]? {
        // Older phones end each line with a carriage return as well.
        let all = lines(output).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let end = all.firstIndex(of: endMarker + "0") else { return nil }
        let names = all[..<end].compactMap { $0.hasPrefix("package:") ? String($0.dropFirst(8)) : nil }.filter(isPackageName)
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX"); dates.timeZone = zone(all[..<end]) ?? timeZone; dates.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var versions: [String: String] = [:], updated: [String: Date] = [:], current: String?
        for line in all[(end + 1)...] {
            if let m = line.wholeMatch(of: #/Package \[([^\]]+)\].*/#) {
                // A system app that was updated is listed a second time with what it shipped as.
                let name = String(m.1)
                current = versions[name] == nil && updated[name] == nil ? name : nil
            } else if let current, line.hasPrefix("versionName=") {
                if versions[current] == nil { versions[current] = String(line.dropFirst(12)) }
            } else if let current, line.hasPrefix("lastUpdateTime=") {
                if updated[current] == nil { updated[current] = dates.date(from: String(line.dropFirst(15))) }
            }
        }
        return Set(names).sorted().map { PhoneApp(package: $0, version: versions[$0].flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }, updated: updated[$0]) }
    }

    /// Such as `ZONE Asia/Kolkata +0530`. The name is better, because it also knows when the clocks change there.
    private static func zone(_ lines: ArraySlice<String>) -> TimeZone? {
        guard let parts = lines.first(where: { $0.hasPrefix("ZONE ") })?.split(separator: " ").dropFirst(), !parts.isEmpty else { return nil }
        if let named = parts.lazy.compactMap({ TimeZone(identifier: String($0)) }).first(where: { _ in true }) { return named }
        guard let m = parts.lazy.compactMap({ $0.wholeMatch(of: #/([+-])(\d\d)(\d\d)/#) }).first, let h = Int(m.2), let min = Int(m.3) else { return nil }
        return TimeZone(secondsFromGMT: (m.1 == "-" ? -1 : 1) * (h * 3600 + min * 60))
    }
}
