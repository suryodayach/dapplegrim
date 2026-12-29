import CryptoKit
import Foundation

/// The small program that runs on the phone while its screen is mirrored: the server of scrcpy, an open-source
/// project (Apache License 2.0). It is fetched from that project's own release, and used only if it is byte for
/// byte the file they published. Nothing is installed on the phone: adb runs it, and it removes itself.
public enum MirrorHelper {
    public static let version = "5.2"
    public static let source = URL(string: "https://github.com/Genymobile/scrcpy/releases/download/v5.2/scrcpy-server-v5.2")!
    public static let page = URL(string: "https://github.com/Genymobile/scrcpy")!
    static let sha256 = "24c077cb675b72adfa759e9d46a561585201a999fba172e196de85c71aae7e56"

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Dapplegrim/mirror")
    }
    public static var installed: URL { folder.appendingPathComponent("scrcpy-server-v" + version) }
    /// Checked each time, so a file that was swapped or cut short on disk is never run.
    public static var isInstalled: Bool { (try? Data(contentsOf: installed)).map(isGenuine) ?? false }

    static func isGenuine(_ file: Data) -> Bool { SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined() == sha256 }

    public static func install() async throws { try await install(to: installed) }

    static func install(to place: URL) async throws {
        let fm = FileManager.default
        let (file, response) = try await URLSession.shared.download(from: source)
        defer { try? fm.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ADBError.failed("GitHub did not send the mirroring helper. Try again in a while.") }
        guard isGenuine(try Data(contentsOf: file)) else { throw ADBError.failed("The mirroring helper that arrived is not the one scrcpy published, so it was not kept.") }
        try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: place.path) { try fm.removeItem(at: place) }
        try fm.moveItem(at: file, to: place)
    }
}
