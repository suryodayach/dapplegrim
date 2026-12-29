import Foundation

extension ADB {
    /// Whether this adb runs at all. A file can be named adb and marked executable without being it.
    public func version() async throws -> String {
        let r = try await ProcessRunner.run(executable, ["version"], timeout: 10)
        guard r.status == 0, r.stdout.contains("Android Debug Bridge") else { throw ADBError.failed("That adb doesn’t run on this Mac.") }
        return r.stdout
    }
}

extension Parse {
    /// What adb and Android say when something fails, in words for people. Each is matched anywhere in the line.
    private static let plainWords: [(String, String)] = [
        ("No space left on device", "The phone is out of space."),
        ("INSTALL_FAILED_INSUFFICIENT_STORAGE", "The phone doesn’t have room for this app."),
        ("INSTALL_FAILED_UPDATE_INCOMPATIBLE", "A copy of this app from another source is already on the phone. Uninstall that one first."),
        ("INSTALL_FAILED_VERSION_DOWNGRADE", "A newer version of this app is already on the phone."),
        ("INSTALL_FAILED_ALREADY_EXISTS", "This app is already on the phone."),
        ("INSTALL_FAILED_OLDER_SDK", "This app needs a newer version of Android than the phone has."),
        ("INSTALL_FAILED_NO_MATCHING_ABIS", "This app wasn’t made for this phone’s processor."),
        ("INSTALL_FAILED_USER_RESTRICTED", "The phone refused. Look for a question on its screen, or turn on “Install via USB” in its Developer options."),
        ("INSTALL_FAILED_VERIFICATION_FAILURE", "The phone’s safety check turned this app down."),
        ("INSTALL_FAILED_TEST_ONLY", "This is a test build, which phones only take from the tools that made it."),
        ("INSTALL_FAILED_MISSING_SPLIT", "This APK is one part of an app that came in several. It can’t be installed by itself."),
        ("INSTALL_PARSE_FAILED", "This file is damaged, or isn’t an Android app."),
        ("INSTALL_FAILED_INVALID_APK", "This file is damaged, or isn’t an Android app."),
        ("DELETE_FAILED_DEVICE_POLICY_MANAGER", "This app manages the phone. Turn that off in the phone’s settings before uninstalling it."),
        ("DELETE_FAILED_INTERNAL_ERROR", "The phone couldn’t uninstall this app. It may already be gone."),
        ("DELETE_FAILED", "The phone wouldn’t uninstall this app."),
        ("Read-only file system", "The phone doesn’t allow changes here."),
        ("Permission denied", "Android doesn’t let a computer do that here."),
        ("Operation not permitted", "Android doesn’t let a computer do that here."),
        ("Directory not empty", "There is already a folder with that name, and it isn’t empty."),
        ("No such file or directory", "It isn’t on the phone any more. Refresh to see what is."),
        ("device unauthorized", "The phone is waiting. Unlock it and tap Allow."),
        ("device offline", "The phone stopped answering. Unplug it and plug it back in."),
        ("no devices/emulators found", "The phone isn’t connected any more."),
        ("device still authorizing", "The phone is waiting. Unlock it and tap Allow."),
        ("protocol fault", "The phone stopped answering. Unplug it and plug it back in."),
        ("connection reset", "The phone stopped answering. Unplug it and plug it back in."),
    ]

    /// adb's own trouble with a file on the Mac reads much like the phone's, and must not be blamed on the phone.
    private static let macWords: [(String, String)] = [
        ("No space left on device", "Your Mac is out of space."),
        ("No such file or directory", "The file isn’t on your Mac any more."),
        ("Permission denied", "macOS doesn’t let Dapplegrim read or write there."),
        ("Operation not permitted", "macOS doesn’t let Dapplegrim read or write there."),
        ("Read-only file system", "That place on your Mac can’t be written to."),
    ]

    public static func plain(_ line: String) -> String {
        // Such as `adb: error: cannot write '/Users/…': No space left on device`. What the phone refuses says "remote".
        if !line.contains("remote"), line.contains("adb: error: cannot ") || line.contains("locally failed") {
            return macWords.first { line.localizedCaseInsensitiveContains($0.0) }?.1 ?? line
        }
        if let found = plainWords.first(where: { line.localizedCaseInsensitiveContains($0.0) }) { return found.1 }
        // `adb: device 'XYZ' not found`, and `pm clear` answering with one word.
        if line.contains("device '") && line.hasSuffix("not found") { return "The phone isn’t connected any more." }
        if ["Failed", "Failure"].contains(line) { return "The phone refused." }
        return line
    }
}
