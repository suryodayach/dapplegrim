import AppKit
import SwiftUI

/// Dapplegrim's colours, which come from its icon.
enum Brand {
    static let orange = NSColor.hex(0xF9943D)
    /// Text on orange.
    static let ink = NSColor.hex(0x08323B)
    /// Behind the files.
    static let paper = NSColor.pair(0xFFFFFF, 0x10242A)
    static let sidebar = NSColor.pair(0x0D4A57, 0x0A3039)
    static let card = NSColor.pair(0x0A3C47, 0x0F4450)
    static let strip = NSColor.pair(0xE8F3F1, 0x0C1B20)
    static let bar = NSColor.pair(0x0D4A57, 0x1C5563)
    static let heading = NSColor.pair(0x0D4A57, 0xD8EEEA)
    /// Quieter text on teal.
    static let mist = NSColor.hex(0xE3F2EF)

    static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let f = NSFont.systemFont(ofSize: size, weight: weight)
        return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? f
    }
}

extension NSColor {
    static func hex(_ v: Int) -> NSColor { NSColor(cgColor: .hex(v))! }
    static func pair(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hex(dark) : hex(light) }
    }
}

extension CGColor {
    static func hex(_ v: Int) -> CGColor {
        CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}

extension CGPath {
    /// A smooth closed outline through the points. Those listed in `sharp` stay corners.
    static func smooth(_ p: [(CGFloat, CGFloat)], sharp: Set<Int> = [], k: CGFloat = 0.17) -> CGPath {
        let n = p.count, path = CGMutablePath()
        func slope(_ i: Int) -> CGPoint {
            if sharp.contains(i) { return .zero }
            let a = p[(i + n - 1) % n], b = p[(i + 1) % n]
            return CGPoint(x: (b.0 - a.0) * k, y: (b.1 - a.1) * k)
        }
        path.move(to: CGPoint(x: p[0].0, y: p[0].1))
        for i in 0..<n {
            let j = (i + 1) % n, from = slope(i), to = slope(j)
            path.addCurve(to: CGPoint(x: p[j].0, y: p[j].1), control1: CGPoint(x: p[i].0 + from.x, y: p[i].1 + from.y), control2: CGPoint(x: p[j].0 - to.x, y: p[j].1 - to.y))
        }
        path.closeSubpath()
        return path
    }
}

/// The main thing to do on a screen is orange. Everything else is quiet.
struct BrandButton: ButtonStyle {
    enum Role { case main, quiet, plain }
    var role = Role.main
    var isLarge = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: isLarge ? 14 : 13, weight: .semibold, design: .rounded))
            .foregroundStyle(role == .main ? Color(nsColor: Brand.ink) : .white)
            .padding(.horizontal, isLarge ? 16 : 11).padding(.vertical, isLarge ? 9 : 6)
            .background(role == .main ? Color(nsColor: Brand.orange) : role == .quiet ? Color(nsColor: .hex(0x0A4550)) : .clear, in: RoundedRectangle(cornerRadius: isLarge ? 10 : 8))
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.45 : c.isPressed ? 0.75 : 1)
    }
}

/// The horse from the icon. It is cut off at the bottom and right, so it belongs in that corner.
struct HorsePortrait: View {
    var isAsleep = false
    static let ratio: CGFloat = 810 / 860

    private static let farEar = CGPath.smooth([(420, 172), (404, 240), (424, 326), (490, 300), (476, 222)], sharp: [0])
    private static let body = CGPath.smooth([(520, 266), (456, 300), (402, 378), (330, 492), (256, 596), (226, 656), (240, 722), (292, 744), (348, 724), (392, 694), (462, 692), (540, 664), (596, 616), (660, 690), (724, 790), (770, 900), (790, 1000), (1010, 1000), (1010, 640), (930, 490), (800, 350), (650, 272)], sharp: [12, 16, 17, 18])
    private static let mane = CGPath.smooth([(414, 392), (428, 310), (462, 236), (520, 204), (610, 206), (730, 240), (850, 330), (950, 450), (1010, 600), (1010, 720), (930, 640), (906, 560), (880, 600), (806, 520), (790, 460), (752, 500), (684, 420), (660, 366), (624, 384), (566, 330), (490, 318)], sharp: [0, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18], k: 0.16)
    private static let nearEar = CGPath.smooth([(540, 150), (504, 220), (500, 300), (528, 350), (572, 318), (590, 232)], sharp: [0])
    private static let spots: [(CGFloat, CGFloat, CGFloat)] = [(742, 610, 24), (820, 672, 32), (752, 716, 22), (842, 776, 26), (890, 600, 22), (800, 850, 24), (894, 850, 22)]

    private static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect { CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r) }

    static func draw(in c: CGContext, asleep: Bool) {
        func fill(_ p: CGPath, _ color: Int) { c.setFillColor(.hex(color)); c.addPath(p); c.fillPath() }
        fill(farEar, 0xBFDAD6); fill(body, 0xF4F7F6)
        c.setFillColor(.hex(0x9CCBC5)); spots.forEach { c.fillEllipse(in: circle($0.0, $0.1, $0.2)) }
        fill(mane, 0xF9943D); fill(nearEar, 0xF4F7F6)
        c.setFillColor(.hex(0x0D4A57)); c.fillEllipse(in: circle(276, 658, 13))
        if asleep {
            c.setStrokeColor(.hex(0x0D4A57)); c.setLineWidth(15); c.setLineCap(.round)
            c.move(to: CGPoint(x: 424, y: 432)); c.addQuadCurve(to: CGPoint(x: 482, y: 436), control: CGPoint(x: 452, y: 462)); c.strokePath()
        } else { c.fillEllipse(in: circle(452, 436, 24)) }
    }

    /// The horse in one colour, for the menu bar.
    static let menuBarImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            let s = r.height / 800
            c.scaleBy(x: s, y: s); c.translateBy(x: -215, y: -145)
            c.setFillColor(.black)
            for p in [farEar, body] { c.addPath(p); c.fillPath() }
            // The mane and the ear stand apart by a thin gap.
            for p in [mane, nearEar] {
                c.setBlendMode(.clear); c.setLineWidth(70); c.addPath(p); c.strokePath()
                c.setBlendMode(.normal); c.addPath(p); c.fillPath()
            }
            c.setBlendMode(.clear); c.fillEllipse(in: circle(414, 500, 34)); c.setBlendMode(.normal)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Dapplegrim"
        return image
    }()

    var body: some View {
        Canvas { g, size in
            g.withCGContext { c in
                c.scaleBy(x: size.width / 810, y: size.width / 810); c.translateBy(x: -200, y: -140)
                Self.draw(in: c, asleep: isAsleep)
            }
        }.aspectRatio(Self.ratio, contentMode: .fit).accessibilityHidden(true)
    }
}

/// Rolling hills under a teal sky, with the horse in the corner.
struct HorseScene<Content: View>: View {
    var isNight = false
    var isAsleep = false
    var horseWidth: CGFloat = 520
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { g in
            let horse = min(horseWidth, g.size.width * 0.5, (g.size.height * 0.86) * HorsePortrait.ratio)
            ZStack(alignment: .topLeading) {
                Color(nsColor: .hex(isNight ? 0x0B3F4B : 0x12808A))
                Hill(points: [0.735, 0.617, 0.647, 0.72, 0.794, 0.676, 0.559]).fill(Color(nsColor: .hex(isNight ? 0x093641 : 0x0F6C78)))
                Hill(points: [0.897, 0.78, 0.823, 0.882, 0.941, 0.823, 0.765]).fill(Color(nsColor: .hex(isNight ? 0x072C36 : 0x0D5C6B)))
                if isNight {
                    Moon().fill(Color(nsColor: .hex(0xF4F7F6))).frame(width: 64, height: 64).position(x: g.size.width * 0.5, y: g.size.height * 0.17)
                }
                HorsePortrait(isAsleep: isNight || isAsleep).frame(width: horse, height: horse / HorsePortrait.ratio)
                    .position(x: g.size.width - horse / 2, y: g.size.height - horse / HorsePortrait.ratio / 2)
                // Room for words, up to where the horse's nose begins.
                content(g.size.width - horse * 0.97 - 16)
            }
        }
        .environment(\.colorScheme, .dark).clipped()
    }

    private struct Hill: Shape {
        let points: [CGFloat]
        func path(in r: CGRect) -> Path {
            func at(_ i: Int, _ x: CGFloat) -> CGPoint { CGPoint(x: r.width * x, y: r.height * points[i]) }
            var p = Path(); p.move(to: at(0, 0))
            p.addCurve(to: at(3, 0.5), control1: at(1, 0.17), control2: at(2, 0.32))
            p.addCurve(to: at(6, 1), control1: at(4, 0.68), control2: at(5, 0.83))
            p.addLine(to: CGPoint(x: r.width, y: r.height)); p.addLine(to: CGPoint(x: 0, y: r.height)); p.closeSubpath()
            return p
        }
    }

    private struct Moon: Shape {
        func path(in r: CGRect) -> Path { Path(ellipseIn: r).subtracting(Path(ellipseIn: r.offsetBy(dx: r.width * 0.42, dy: -r.height * 0.2).insetBy(dx: r.width * 0.06, dy: r.height * 0.06))) }
    }
}
