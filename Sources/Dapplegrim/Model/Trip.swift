import DapplegrimCore
import Foundation
import Observation

/// Everything sent or saved in one go. The horse runs once for all of it.
@MainActor @Observable
final class Trip: Identifiable {
    let id = UUID()
    /// Sizes of files that may still come. Finder asks for dragged files one after another.
    var planned: [Int64] = []
    /// The user called all of it off.
    fileprivate(set) var isStopped = false
    fileprivate(set) var started: Date?
    /// Progress when it started, which isn't zero after a retry.
    @ObservationIgnored fileprivate var base = 0.0
    /// The planned files that never came aren't coming any more.
    var gaveUp = false
    /// How far the end of a trip has been shown: the horse fades, the lane goes, then the result.
    var isFading = false
    var isAtRest = false
    var isDismissed = false

    fileprivate func wake() { isStopped = false; gaveUp = false; isFading = false; isAtRest = false; isDismissed = false }
}

/// How far a trip is, worked out from its transfers.
struct TripStatus: Equatable {
    var count = 0, done = 0, failed = 0, active = 0
    /// Nil when there is nothing to go by, as for a single install.
    var fraction: Double?
    var bytes: Int64?, totalBytes: Int64?
    var isWaitingForMore = false
    var isOver: Bool { active == 0 && !isWaitingForMore }

    @MainActor init(_ trip: Trip, _ parts: [Transfer]) {
        let extra = trip.gaveUp || trip.isStopped ? [] : Array(trip.planned.dropFirst(parts.count))
        count = trip.isStopped ? max(parts.count, trip.planned.count) : parts.count + extra.count
        for p in parts {
            switch p.state { case .done: done += 1; case .failed: failed += 1; case .waiting, .running: active += 1; case .cancelled: break }
        }
        isWaitingForMore = active == 0 && !extra.isEmpty && !parts.isEmpty
        if count == 1, let p = parts.first, p.isActive, p.progress == nil { return }
        // A folder's size isn't known, so it counts as an average file.
        let sizes = parts.map(\.size) + extra, known = sizes.filter { $0 > 0 }
        let average = known.isEmpty ? 1 : Double(known.reduce(0, +)) / Double(known.count)
        func weight(_ s: Int64) -> Double { s > 0 ? Double(s) : average }
        let copied = parts.reduce(0.0) { $0 + weight($1.size) * ($1.isActive ? $1.progress ?? 0 : 1) }
        let total = sizes.reduce(0.0) { $0 + weight($1) }
        fraction = total > 0 ? min(copied / total, 1) : 0
        if known.count == sizes.count, !sizes.isEmpty { bytes = Int64(copied); totalBytes = Int64(total) }
    }

    /// Such as "12 MB of 40 MB, 8 sec left".
    @MainActor func detail(_ trip: Trip, now: Date = .now) -> String? {
        guard let fraction, fraction > 0 else { return nil }
        var parts: [String] = []
        if let bytes, let totalBytes { parts.append("\(bytes.formatted(.byteCount(style: .file))) of \(totalBytes.formatted(.byteCount(style: .file)))") }
        // Early estimates swing too wildly to be useful.
        if let started = trip.started, fraction < 1, fraction > trip.base, now.timeIntervalSince(started) > 2 {
            let left = now.timeIntervalSince(started) * (1 - fraction) / (fraction - trip.base)
            parts.append(Duration.seconds(max(left, 1).rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)) + " left")
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

extension TransferQueue {
    func parts(_ trip: Trip) -> [Transfer] { all.filter { $0.trip === trip } }
    func status(_ trip: Trip) -> TripStatus { TripStatus(trip, parts(trip)) }

    /// The trip to show: the one under way, else one that went wrong, else the last that ended well.
    var showing: Trip? {
        if let t = all.first(where: { $0.state == .running && !$0.kind.skipsLine }) ?? all.first(where: \.isActive) { return t.trip }
        var last: Trip?
        for t in all.reversed() where !t.trip.isDismissed {
            let s = status(t.trip)
            if s.isWaitingForMore || s.failed > 0 || (t.trip.isStopped && s.done > 0) { return t.trip }
            if s.done > 0, last == nil { last = t.trip }
        }
        return last
    }

    /// Calls off the whole trip. What has already arrived stays.
    func stop(_ trip: Trip) {
        trip.isStopped = true
        // Waiting ones first, or one of them would start as soon as the running one ends.
        for t in parts(trip) where t.state == .waiting { cancel(t) }
        for t in parts(trip) where t.state == .running { cancel(t) }
    }

    func retryFailed(_ trip: Trip) { for t in parts(trip) { if case .failed = t.state { retry(t) } } }

    func woke(_ trip: Trip) {
        if !parts(trip).contains(where: \.isActive) { trip.started = nil }
        trip.wake()
    }
    func began(_ trip: Trip) {
        guard trip.started == nil else { return }
        trip.started = .now
        trip.base = status(trip).fraction ?? 0
    }
}
