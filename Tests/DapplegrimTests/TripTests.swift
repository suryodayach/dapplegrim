@testable import DapplegrimCore
import XCTest
@testable import Dapplegrim

/// Several files sent in one go.
@MainActor
final class TripTests: XCTestCase {
    private let queue = TransferQueue()

    /// A copy that reports halfway, then waits to be told how it ends.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock(); private var result: Result<Void, Error>?
        func finish(_ r: Result<Void, Error> = .success(())) { lock.withLock { result = r } }
        func wait() async throws {
            while true {
                if let r = lock.withLock({ result }) { return try r.get() }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }
    private func add(_ name: String, _ size: Int64, _ trip: Trip, copy: Transfer.Copy? = nil) -> Gate {
        let g = Gate()
        queue.add(Transfer(name: name, kind: .download, size: size, trip: trip, copy: copy, work: { p in p(0.5); try await g.wait() }))
        return g
    }
    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }

    func testProgressCoversEveryFileBySize() async throws {
        let trip = Trip(), a = add("a", 100, trip), b = add("b", 300, trip)
        try await wait("a at half") { self.queue.status(trip).fraction == 0.125 }
        XCTAssertTrue(queue.showing === trip)
        a.finish()
        try await wait("b at half") { self.queue.status(trip).fraction == 0.625 }
        XCTAssertEqual(queue.status(trip).bytes, 250); XCTAssertEqual(queue.status(trip).totalBytes, 400)
        b.finish()
        try await wait("the end") { self.queue.status(trip).isOver }
        XCTAssertEqual(queue.status(trip).fraction, 1); XCTAssertEqual(queue.status(trip).done, 2)
    }

    func testAFolderCountsAsAnAverageFile() async throws {
        let trip = Trip(), a = add("a", 100, trip), folder = add("folder", 0, trip)
        a.finish()
        try await wait("folder at half") { self.queue.status(trip).fraction == 0.75 }
        XCTAssertNil(queue.status(trip).totalBytes)
        folder.finish()
    }

    func testStoppingKeepsWhatIsDoneAndLeavesOtherTripsAlone() async throws {
        let trip = Trip(), other = Trip(), a = add("a", 1, trip); _ = add("b", 1, trip); _ = add("c", 1, trip)
        let d = add("d", 1, other)
        a.finish()
        try await wait("b") { self.queue.all[1].state == .running }
        queue.stop(trip)
        try await wait("the end") { self.queue.status(trip).isOver }
        XCTAssertEqual(queue.parts(trip).map(\.state), [.done, .cancelled, .cancelled])
        try await wait("d") { self.queue.all[3].state == .running }
        XCTAssertTrue(queue.showing === other)
        d.finish()
        try await wait("d done") { self.queue.activeCount == 0 }
        XCTAssertTrue(queue.showing === trip, "still asks what to do with a")
        trip.isDismissed = true
        XCTAssertTrue(queue.showing === other)
    }

    func testOneFailureDoesNotStopTheRest() async throws {
        let trip = Trip(), a = add("a", 1, trip), b = add("b", 1, trip)
        a.finish(.failure(ADBError.failed("no"))); b.finish()
        try await wait("the end") { self.queue.status(trip).isOver }
        XCTAssertEqual(queue.status(trip).failed, 1); XCTAssertEqual(queue.status(trip).done, 1)
        trip.isDismissed = true
        queue.retryFailed(trip)
        XCTAssertFalse(trip.isDismissed); XCTAssertEqual(queue.status(trip).active, 1)
        queue.stop(trip)
    }

    func testDraggedFilesArriveOneByOne() async throws {
        let trip = Trip(), later = Trip()
        trip.planned = [100, 100, 200]
        let a = add("a", 100, trip), x = add("x", 1, later)
        XCTAssertEqual(queue.status(trip).count, 3)
        try await wait("a at half") { self.queue.status(trip).fraction == 0.125 }
        let b = add("b", 100, trip)
        a.finish()
        try await wait("b before x") { self.queue.all[2].state == .running }
        XCTAssertEqual(queue.all[1].state, .waiting)
        b.finish(); x.finish()
        try await wait("both") { self.queue.activeCount == 0 }
        XCTAssertTrue(queue.status(trip).isWaitingForMore); XCTAssertFalse(queue.status(trip).isOver)
        trip.gaveUp = true
        XCTAssertTrue(queue.status(trip).isOver); XCTAssertEqual(queue.status(trip).count, 2)
    }

    func testTheHorseKeepsItsNaturalSpeed() {
        let far = HorseProgress.Lane.time(from: 0, to: 680)
        XCTAssertEqual(far, 4, accuracy: 0.001)
        XCTAssertEqual(HorseProgress.Lane.time(from: 100, to: 101), 0.35)
    }
}
