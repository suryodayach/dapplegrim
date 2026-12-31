import DapplegrimCore
import Foundation
import Observation

@MainActor @Observable
final class Transfer: Identifiable {
    enum State: Equatable { case waiting, running, done, cancelled, failed(String) }
    enum Kind {
        case upload, download, install, open, screenshot
        /// Fetched so it can go on the Mac's clipboard.
        case copy
        /// An app's logs or its last crash, as text for the clipboard.
        case logs
        /// Too short, or too tied to this moment, to wait behind a long copy.
        var skipsLine: Bool { self == .open || self == .screenshot || self == .logs }
        /// Where it is headed, and what to call it once it is there.
        var heading: String { switch self { case .upload, .install: "To phone"; case .download, .open: "To Mac"; case .screenshot, .copy, .logs: "To clipboard" } }
        var outcome: String { switch self { case .upload: "Sent to phone"; case .install: "Installed"; case .download, .open: "Saved to Mac"; case .screenshot, .copy, .logs: "Copied. Paste it anywhere." } }
    }
    typealias Work = @Sendable (@escaping @Sendable (Double) -> Void) async throws -> Void

    let id: UUID
    let name: String
    let kind: Kind
    let result: URL?
    /// Zero when unknown, as for folders.
    let size: Int64
    let trip: Trip
    /// Where the finished copy is, if it can be taken away again. Not for one that replaced an older file.
    enum Copy { case mac(URL), phone(serial: String, file: RemoteFile) }
    let copy: Copy?
    /// The phone and folder an upload is going to.
    let destination: String?
    fileprivate(set) var started: Date?
    fileprivate(set) var progress: Double?
    fileprivate(set) var state = State.waiting
    @ObservationIgnored fileprivate var task: Task<Void, Never>?
    @ObservationIgnored fileprivate let work: Work
    @ObservationIgnored fileprivate let completion: (Error?) -> Void

    var isActive: Bool { state == .waiting || state == .running }

    init(id: UUID = UUID(), name: String, kind: Kind, result: URL? = nil, size: Int64 = 0, destination: String? = nil, trip: Trip? = nil, copy: Copy? = nil, work: @escaping Work, completion: @escaping (Error?) -> Void = { _ in }) {
        self.id = id; self.name = name; self.kind = kind; self.result = result; self.size = size; self.destination = destination; self.trip = trip ?? Trip(); self.copy = copy; self.work = work; self.completion = completion
    }
}

/// Runs copies one at a time, because parallel ones compete for the same cable.
/// Opening a file skips the line, so a preview never waits behind a long copy.
/// So does a screenshot, which should show the screen as it is now.
@MainActor @Observable
final class TransferQueue {
    private(set) var all: [Transfer] = []
    var activeCount: Int { all.count { $0.isActive } }
    @ObservationIgnored private weak var lastTrip: Trip?
    @ObservationIgnored private var awake: NSObjectProtocol?

    func add(_ t: Transfer) {
        woke(t.trip)
        all.append(t)
        if t.kind.skipsLine { start(t) } else { startNext() }
    }

    func cancel(_ t: Transfer) {
        if t.state == .waiting { t.state = .cancelled; t.completion(CancellationError()) } else { t.task?.cancel() }
    }

    /// Puts a failed transfer back in the line.
    func retry(_ t: Transfer) {
        guard !t.isActive, t.state != .done else { return }
        woke(t.trip)
        t.progress = nil; t.started = nil
        t.state = .waiting
        if t.kind.skipsLine { start(t) } else { startNext() }
    }

    /// Stops the Mac from sleeping halfway through a copy.
    private func updateAwake() {
        if activeCount > 0, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying files")
        } else if activeCount == 0, let a = awake {
            ProcessInfo.processInfo.endActivity(a); awake = nil
        }
    }

    /// Forgets a trip that is over.
    func remove(_ trip: Trip) { all.removeAll { $0.trip === trip && !$0.isActive } }

    func clearFinished() { all.removeAll { !$0.isActive } }

    /// Stops everything and waits for temporary files to be removed.
    func shutDown() async {
        let running = all.filter { $0.state == .running }
        all.filter(\.isActive).forEach(cancel)
        for t in running { await t.task?.value }
    }

    private func startNext() {
        guard !all.contains(where: { $0.state == .running && !$0.kind.skipsLine }),
              // A trip under way finishes before the next one starts.
              let t = all.first(where: { $0.state == .waiting && $0.trip === lastTrip }) ?? all.first(where: { $0.state == .waiting }) else { return }
        lastTrip = t.trip
        start(t)
    }

    private func start(_ t: Transfer) {
        t.state = .running
        t.started = .now
        began(t.trip)
        updateAwake()
        t.task = Task {
            let gate = ProgressGate()
            var failure: Error?
            do {
                try await t.work { p in
                    if gate.shouldReport(p) { Task { @MainActor in t.progress = p } }
                }
                t.state = .done
            } catch {
                failure = error
                t.state = error is CancellationError ? .cancelled : .failed(error.localizedDescription)
            }
            t.completion(failure)
            // Opened files are not something to keep a record of.
            if t.kind == .open, !parts(t.trip).contains(where: \.isActive) { all.removeAll { $0.trip === t.trip && ($0.state == .done || $0.state == .cancelled) } }
            startNext()
            updateAwake()
        }
    }
}

/// adb reports progress far more often than the screen needs.
private final class ProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1.0
    func shouldReport(_ p: Double) -> Bool {
        lock.withLock {
            guard p > last, p - last >= 0.01 || p >= 1 else { return false }
            last = p
            return true
        }
    }
}
