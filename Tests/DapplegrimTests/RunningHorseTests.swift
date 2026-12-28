import AppKit
import XCTest
@testable import Dapplegrim

@MainActor
final class RunningHorseTests: XCTestCase {
    /// The end of the stride has to meet its start, or the horse would twitch every half second.
    func testStrideLoops() {
        let a = RunningHorse(), b = RunningHorse()
        a.pose(0); b.pose(1)
        func turns(_ l: CALayer) -> [CGFloat] { let t = l.affineTransform(); return [t.a, t.b, t.tx, t.ty] + (l.sublayers ?? []).flatMap(turns) }
        for (x, y) in zip(turns(a.layer), turns(b.layer)) { XCTAssertEqual(x, y, accuracy: 0.0001) }
    }

    func testFollowsProgressInsideTheLane() {
        let lane = HorseProgress.Lane(frame: NSRect(x: 0, y: 0, width: 400, height: HorseProgress.Lane.height))
        var last = -1.0
        for v in [0, 0.3, 0.7, 1.0] {
            lane.value = v; lane.layout()
            let x = lane.horse.layer.position.x, half = lane.horse.layer.frame.width / 2
            XCTAssertGreaterThan(Double(x), last); XCTAssertGreaterThanOrEqual(x - half, 0); XCTAssertLessThanOrEqual(x + half, 400)
            last = Double(x)
        }
        XCTAssertEqual(lane.accessibilityValue() as? NSNumber, 1)
    }

    func testRestsOutsideAWindow() {
        let lane = HorseProgress.Lane(frame: NSRect(x: 0, y: 0, width: 400, height: 42))
        XCTAssertFalse(lane.horse.isRunning)
        lane.horse.run(); XCTAssertTrue(lane.horse.isRunning)
        lane.horse.stop(); XCTAssertFalse(lane.horse.isRunning)
    }
}
