import AppKit
import SwiftUI

/// Dapplegrim at a gallop, seen from the side and facing right.
///
/// Each part is a layer that turns around its joint. The whole stride is handed to Core
/// Animation once, which then plays it by itself, so no code of ours runs for each frame.
@MainActor
final class RunningHorse {
    /// The drawing's own size. The hooves touch the ground at `ground`.
    static let size = CGSize(width: 124, height: 92), ground: CGFloat = 84.5
    static let stride: CFTimeInterval = 0.52

    let layer = CALayer()
    private let body = CALayer()
    private var parts: [(layer: CALayer, angle: (Double) -> Double)] = []

    init() {
        layer.bounds = CGRect(origin: .zero, size: Self.size)
        body.frame = layer.bounds
        let white = CGColor.hex(0xF4F7F6), shade = CGColor.hex(0xBFDAD6), orange = CGColor.hex(0xF9943D), dark = CGColor.hex(0x0D4A57), spot = CGColor.hex(0x9CCBC5)

        // The legs on the far side go behind the body, in shade and a little out of step.
        leg(at: CGPoint(x: 41, y: 49), hind: true, phase: 0.12, color: shade)
        leg(at: CGPoint(x: 77, y: 51), hind: false, phase: 0.62, color: shade)
        part([(33, 35), (22, 32), (11, 38), (2, 50), (12, 47), (8, 57), (20, 49), (33, 45)], sharp: [3, 4, 5], color: orange, joint: CGPoint(x: 33, y: 39)) { 0.16 * sin(2 * .pi * ($0 - 0.1)) }
        leg(at: CGPoint(x: 37, y: 50), hind: true, phase: 0, color: white)
        leg(at: CGPoint(x: 73, y: 52), hind: false, phase: 0.5, color: white)
        shape([(30, 36), (44, 33), (60, 36), (76, 33), (85, 42), (82, 54), (70, 59), (54, 57), (40, 60), (29, 52)], color: white, in: body)
        for (x, y, r) in [(37, 42, 2.6), (44, 48, 3.4), (50, 41, 2.2), (36, 51, 2.2), (57, 48, 2.4)] as [(CGFloat, CGFloat, CGFloat)] { dot(x, y, r, spot, in: body) }

        // The neck and head nod together, and the mane streams behind them.
        let neck = part([(68, 38), (80, 24), (92, 11), (101, 12), (108, 20), (117, 29), (116, 35), (109, 36), (99, 30), (93, 34), (88, 46), (80, 54)], sharp: [], color: white, joint: CGPoint(x: 78, y: 44)) { 0.09 * sin(2 * .pi * ($0 + 0.05)) }
        shape([(94, 13), (93, 3), (100, 10)], sharp: [1], color: shade, in: neck)
        part([(100, 14), (95, 8), (85, 10), (74, 18), (60, 24), (68, 27), (58, 34), (70, 34), (66, 42), (78, 35), (88, 24)], sharp: [4, 5, 6, 7, 8], color: orange, joint: CGPoint(x: 90, y: 16), in: neck) { 0.08 * sin(2 * .pi * ($0 - 0.15)) }
        shape([(96, 14), (98, 2), (103, 12)], sharp: [1], color: white, in: neck)
        dot(103, 20, 1.9, dark, in: neck); dot(114, 31, 1.1, dark, in: neck)

        layer.addSublayer(body)
        pose(0.3)
    }

    // MARK: Moving

    /// The body is highest with the legs gathered under it, when no hoof is on the ground.
    private static func lift(_ t: Double) -> Double { -2.6 * (0.5 + 0.5 * cos(2 * .pi * t)) }
    private static func rock(_ t: Double) -> Double { 0.055 * sin(2 * .pi * (t + 0.2)) }

    /// Holds one moment of the stride, from 0 to 1.
    func pose(_ t: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for p in parts { p.layer.setAffineTransform(CGAffineTransform(rotationAngle: p.angle(t))) }
        body.setAffineTransform(CGAffineTransform(translationX: 0, y: Self.lift(t)).rotated(by: Self.rock(t)))
        CATransaction.commit()
    }

    var isRunning: Bool { body.animation(forKey: "lift") != nil }

    func run() {
        guard !isRunning else { return }
        for p in parts { p.layer.add(Self.loop("transform.rotation.z", p.angle), forKey: "turn") }
        body.add(Self.loop("transform.translation.y", Self.lift), forKey: "lift")
        body.add(Self.loop("transform.rotation.z", Self.rock), forKey: "rock")
    }

    func stop() {
        parts.forEach { $0.layer.removeAllAnimations() }
        body.removeAllAnimations()
    }

    private static func loop(_ key: String, _ value: (Double) -> Double) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: key), steps = 16
        a.values = (0...steps).map { value(Double($0) / Double(steps)) }
        a.calculationMode = .linear
        a.duration = stride
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        return a
    }

    // MARK: Drawing

    private func leg(at joint: CGPoint, hind: Bool, phase: Double, color: CGColor) {
        let reach = hind ? 0.72 : 0.78, middle = hind ? 0.02 : -0.06
        // Positive turns swing the hoof back. It folds up on its way forward again.
        let upper = part([(-6, -6), (6, -6), (4, 9), (2.6, 18), (-2.6, 18), (-4.4, 8)].map { ($0.0 + joint.x, $0.1 + joint.y) }, sharp: [], color: color, joint: joint) {
            middle - reach * cos(2 * .pi * ($0 - phase))
        }
        let knee = CGPoint(x: joint.x, y: joint.y + 16)
        let lower = part([(-2.7, -2), (2.7, -2), (2, 8), (2.4, 15), (-2.4, 15), (-2, 8)].map { ($0.0 + knee.x, $0.1 + knee.y) }, sharp: [], color: color, joint: knee, in: upper) {
            0.12 + 1.25 * pow(max(0, -sin(2 * .pi * ($0 - phase))), 1.3)
        }
        shape([(-2.7, 14), (2.7, 14), (4, 19), (-3, 19)].map { ($0.0 + knee.x, $0.1 + knee.y) }, sharp: [0, 1, 2, 3], color: CGColor.hex(0x08323B), in: lower)
    }

    /// A shape that turns around `joint`. Everything keeps the drawing's own coordinates.
    @discardableResult
    private func part(_ points: [(CGFloat, CGFloat)], sharp: Set<Int>, color: CGColor, joint: CGPoint, in parent: CALayer? = nil, angle: @escaping (Double) -> Double) -> CALayer {
        let l = shape(points, sharp: sharp, color: color, in: parent ?? body)
        l.anchorPoint = CGPoint(x: joint.x / Self.size.width, y: joint.y / Self.size.height)
        l.position = joint
        parts.append((l, angle))
        return l
    }

    @discardableResult
    private func shape(_ p: [(CGFloat, CGFloat)], sharp: Set<Int> = [], color: CGColor, in parent: CALayer) -> CALayer {
        add(CGPath.smooth(p, sharp: sharp), color, to: parent)
    }

    private func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: CGColor, in parent: CALayer) {
        add(CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil), color, to: parent)
    }

    @discardableResult
    private func add(_ path: CGPath, _ color: CGColor, to parent: CALayer) -> CALayer {
        let l = CAShapeLayer()
        l.frame = CGRect(origin: .zero, size: Self.size)
        l.path = path
        l.fillColor = color
        parent.addSublayer(l)
        return l
    }
}

/// A transfer's progress, as Dapplegrim galloping along a line.
struct HorseProgress: NSViewRepresentable {
    /// Nil when the size isn't known. The horse then crosses the lane over and over.
    let value: Double?
    /// The copy is over. The horse fades out wherever it has got to.
    var isOver = false

    func makeNSView(context: Context) -> Lane { Lane() }
    func updateNSView(_ v: Lane, context: Context) { v.value = value; v.isOver = isOver }

    final class Lane: NSView {
        static let height: CGFloat = 42
        var value: Double? { didSet { if value != oldValue { move(animated: true) } } }
        var isOver = false { didSet { if isOver != oldValue { fade() } } }
        /// Points per second. Any faster and the horse seems to slide instead of run.
        static let speed: CGFloat = 170
        private var laidOut: CGFloat = 0
        private(set) var horse = RunningHorse()
        private let line = CALayer(), done = CALayer()
        private var observers: [(NotificationCenter, NSObjectProtocol)] = []

        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            line.backgroundColor = CGColor.hex(0x2F7F8B)
            done.backgroundColor = CGColor.hex(0xF9943D)
            for l in [line, done] { l.anchorPoint = .zero; l.cornerRadius = 1.5; layer?.addSublayer(l) }
            horse.layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
            layer?.addSublayer(horse.layer)
            setAccessibilityElement(true)
            setAccessibilityRole(.progressIndicator)
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        deinit { observers.forEach { $0.0.removeObserver($0.1) } }

        private let scale: CGFloat = 0.4, margin: CGFloat = 16
        private var top: CGFloat { bounds.height - 7 }
        /// Where the horse's nose is.
        private func x(_ v: Double) -> CGFloat { margin + max(0, bounds.width - 2 * margin) * min(max(v, 0), 1) }

        override func layout() {
            super.layout()
            // Only a new width moves the horse at once. It may be running behind the line.
            if bounds.width != laidOut { laidOut = bounds.width; move(animated: false) }
        }

        private func fade() {
            CATransaction.begin(); CATransaction.setAnimationDuration(0.45)
            horse.layer.opacity = isOver ? 0 : 1
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach { $0.0.removeObserver($0.1) }; observers = []
            guard let window else { horse.stop(); return }
            func on(_ c: NotificationCenter, _ n: Notification.Name, _ o: Any?) {
                observers.append((c, c.addObserver(forName: n, object: o, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.restart() } }))
            }
            on(.default, NSWindow.didChangeOcclusionStateNotification, window)
            on(NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, nil)
            restart()
        }

        private var isStill: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

        /// Rests while nobody can see it, and for people who asked for less motion.
        private func restart() {
            if isStill || window?.occlusionState.contains(.visible) != true { horse.stop() } else { horse.run() }
            move(animated: false)
        }

        static func time(from: CGFloat, to: CGFloat) -> Double { max(0.35, Double(abs(to - from) / speed)) }

        private func move(animated: Bool) {
            guard bounds.width > 0 else { return }
            setAccessibilityValue(value.map { NSNumber(value: $0) })
            let half = RunningHorse.size.width * scale / 2, y = top - (RunningHorse.ground - RunningHorse.size.height / 2) * scale + 1
            CATransaction.begin()
            // Progress comes in small steps. Gliding between them looks like steady running.
            if animated, !isStill { CATransaction.setAnimationDuration(0.35); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear)) } else { CATransaction.setDisableActions(true) }
            line.position = CGPoint(x: margin, y: top); line.bounds = CGRect(x: 0, y: 0, width: max(0, bounds.width - 2 * margin), height: 3)
            done.position = line.position
            done.bounds = CGRect(x: 0, y: 0, width: x(value ?? 0) - margin, height: 3)
            CATransaction.commit()
            // Starts just inside the lane, so the whole horse can be seen from the first moment.
            let goal = max(x(value ?? 0) - half, margin + half)
            let now = horse.layer.animationKeys()?.contains("go") == true || horse.layer.animationKeys()?.contains("cross") == true ? horse.layer.presentation()?.position.x : nil
            let from = now ?? horse.layer.position.x
            horse.layer.removeAnimation(forKey: "cross"); horse.layer.removeAnimation(forKey: "go")
            CATransaction.begin(); CATransaction.setDisableActions(true)
            horse.layer.position = CGPoint(x: goal, y: y)
            CATransaction.commit()
            if animated, !isStill, value != nil, abs(goal - from) > 0.5 {
                let a = CABasicAnimation(keyPath: "position.x")
                a.fromValue = from; a.toValue = goal
                a.duration = Self.time(from: from, to: goal)
                horse.layer.add(a, forKey: "go")
            }
            if value == nil, horse.isRunning {
                let a = CABasicAnimation(keyPath: "position.x")
                a.fromValue = -half; a.toValue = bounds.width + half
                a.duration = Double((bounds.width + 2 * half) / Self.speed)
                a.repeatCount = .infinity; a.isRemovedOnCompletion = false
                horse.layer.add(a, forKey: "cross")
            }
        }
    }
}
