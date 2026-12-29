import Darwin
import Foundation

/// One connection to the helper on the phone, through adb.
final class MirrorSocket: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var isClosed = false

    init(port: UInt16) throws {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MirrorError.ended }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET); address.sin_port = port.bigEndian; address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard result == 0 else { Darwin.close(fd); throw MirrorError.ended }
    }

    func read(_ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count), got = 0
        while got < count {
            let n = bytes.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, count - got, 0) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw MirrorError.ended }
            got += n
        }
        return bytes
    }

    func write(_ data: Data) throws {
        try lock.withLock {
            guard !isClosed else { throw MirrorError.ended }
            var sent = 0
            while sent < data.count {
                let n = data.withUnsafeBytes { send(fd, $0.baseAddress! + sent, data.count - sent, 0) }
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw MirrorError.ended }
                sent += n
            }
        }
    }

    /// Wakes whoever is waiting to read, too.
    func close() {
        lock.withLock {
            guard !isClosed else { return }
            isClosed = true
            shutdown(fd, SHUT_RDWR); Darwin.close(fd)
        }
    }
}

/// The phone's screen arriving, and the way to work the phone from the Mac. Ends when it is closed or the phone goes.
public final class MirrorLink: @unchecked Sendable {
    public let name: String
    private let video: MirrorSocket, control: MirrorSocket
    private let cleanUp: @Sendable () -> Void
    private let lock = NSLock()
    private var isOver = false

    init(name: String, video: MirrorSocket, control: MirrorSocket, cleanUp: @escaping @Sendable () -> Void) {
        self.name = name; self.video = video; self.control = control; self.cleanUp = cleanUp
    }

    /// Starts reading. Pictures come in order on one thread. `ended` is called once, with nil when it was closed from here.
    public func start(packet: @escaping @Sendable (MirrorPacket) -> Void, clipboard: @escaping @Sendable (String) -> Void, ended: @escaping @Sendable (Error?) -> Void) {
        let video = video, control = control
        Thread.detachNewThread { [self] in
            var failure: Error?
            do { while true { packet(try MirrorWire.packet(video.read)) } } catch { failure = error }
            let wasOpen = finish()
            ended(wasOpen ? failure : nil)
        }
        Thread.detachNewThread {
            do { while true { if let text = try MirrorWire.clipboard(control.read) { clipboard(text) } } } catch {}
        }
    }

    /// A touch, a key or anything else from `MirrorControl`. Quietly dropped once the phone has gone.
    public func send(_ message: Data) { try? control.write(message) }

    public func close() { _ = finish() }

    /// Returns whether this was what ended it.
    private func finish() -> Bool {
        let first = lock.withLock { let was = !isOver; isOver = true; return was }
        if first { video.close(); control.close(); cleanUp() }
        return first
    }
}

extension ADB {
    /// Where the helper is put on the phone. It deletes itself from there as it starts.
    static let mirrorPath = "/data/local/tmp/dapplegrim-mirror.jar"

    /// Starts the helper on the phone and connects to it. `helper` is scrcpy's server, of exactly `MirrorHelper.version`.
    public func mirror(_ serial: String, helper: URL, maxSize: Int = 1920) async throws -> MirrorLink {
        let push = try await ProcessRunner.run(executable, ["-s", serial, "push", helper.path, Self.mirrorPath], timeout: 60)
        guard push.status == 0 else { throw Self.error(push) }
        // The id keeps two mirrors of one phone apart. Only 31 bits, because the phone reads it as a signed number.
        let id = String(format: "%08x", UInt32.random(in: 0...0x7FFF_FFFF))
        let forward = try await ProcessRunner.run(executable, ["-s", serial, "forward", "tcp:0", "localabstract:scrcpy_" + id], timeout: 15)
        guard forward.status == 0, let port = UInt16(forward.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw Self.error(forward) }
        let executable = executable, said = Said()
        let command = "CLASSPATH=\(Self.mirrorPath) app_process / com.genymobile.scrcpy.Server \(MirrorHelper.version) scid=\(id) log_level=info tunnel_forward=true audio=false clipboard_autosync=false max_size=\(maxSize) max_fps=60"
        let helperRun = Task.detached { _ = try? await ProcessRunner.run(executable, ["-s", serial, "shell", command], timeout: nil) { said.add($0) } }
        let cleanUp: @Sendable () -> Void = {
            helperRun.cancel()
            Task.detached { _ = try? await ProcessRunner.run(executable, ["-s", serial, "forward", "--remove", "tcp:\(port)"], timeout: 15) }
        }
        do {
            // adb takes the connection whether or not the helper is up yet. Its first byte shows that it is.
            var video: MirrorSocket?
            for _ in 0..<100 where video == nil {
                try Task.checkCancellation()
                let s = try MirrorSocket(port: port)
                if (try? s.read(1)) != nil { video = s } else { s.close(); try await Task.sleep(for: .milliseconds(100)) }
            }
            guard let video else { throw ADBError.failed(said.last.map(Parse.plain) ?? "The phone didn’t start sending its screen.") }
            // The phone names itself only once both connections are made.
            let control = try MirrorSocket(port: port)
            do {
                let name = try MirrorWire.name(video.read)
                try MirrorWire.codec(video.read)
                return MirrorLink(name: name, video: video, control: control, cleanUp: cleanUp)
            } catch { video.close(); control.close(); throw error }
        } catch { cleanUp(); throw error }
    }
}

/// What the helper printed, for when it fails to start.
private final class Said: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    func add(_ data: Data) { lock.withLock { text = String((text + String(decoding: data, as: UTF8.self)).suffix(4000)) } }
    var last: String? {
        lock.withLock { text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { $0.contains("ERROR") || $0.contains("Exception") } }
    }
}
