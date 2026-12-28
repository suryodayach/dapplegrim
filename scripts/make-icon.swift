// Draws Resources/AppIcon.icns and the README's docs/icon.png. Run: swift scripts/make-icon.swift
import AppKit

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

/// A smooth closed shape through the points. Those listed in `sharp` stay corners.
func blob(_ pts: [(CGFloat, CGFloat)], sharp: Set<Int>, k: CGFloat = 0.17) -> NSBezierPath {
    let n = pts.count, path = NSBezierPath()
    func slope(_ i: Int) -> (CGFloat, CGFloat) {
        if sharp.contains(i) { return (0, 0) }
        let a = pts[(i - 1 + n) % n], b = pts[(i + 1) % n]
        return ((b.0 - a.0) * k, (b.1 - a.1) * k)
    }
    path.move(to: NSPoint(x: pts[0].0, y: pts[0].1))
    for i in 0..<n {
        let j = (i + 1) % n, from = slope(i), to = slope(j)
        path.curve(to: NSPoint(x: pts[j].0, y: pts[j].1), controlPoint1: NSPoint(x: pts[i].0 + from.0, y: pts[i].1 + from.1),
                   controlPoint2: NSPoint(x: pts[j].0 - to.0, y: pts[j].1 - to.1))
    }
    path.close()
    return path
}

func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)).fill() }

/// Dapplegrim, the dappled horse. Points are on a 1024 grid that counts down from the top.
func drawHorse() {
    let white = color(0xF4F7F6), dark = color(0x0D4A57)
    color(0xBFDAD6).setFill() // The far ear.
    blob([(420,172),(404,240),(424,326),(490,300),(476,222)], sharp: [0]).fill()
    white.setFill()
    let body = blob([(520,266),(456,300),(402,378),(330,492),(256,596),(226,656),(240,722),(292,744),(348,724),(392,694),(462,692),(540,664),(596,616),(660,690),(724,790),(770,900),(790,1000),(1010,1000),(1010,640),(930,490),(800,350),(650,272)], sharp: [12,16,17,18])
    body.fill()
    NSGraphicsContext.saveGraphicsState()
    body.addClip()
    color(0x9CCBC5).setFill()
    for (x, y, r) in [(742,610,24),(820,672,32),(752,716,22),(842,776,26),(890,600,22),(800,850,24),(894,850,22)] as [(CGFloat, CGFloat, CGFloat)] { dot(x, y, r) }
    NSGraphicsContext.restoreGraphicsState()
    // The mane starts between the ears, so the near ear goes on top of it.
    color(0xF9943D).setFill()
    blob([(414,392),(428,310),(462,236),(520,204),(610,206),(730,240),(850,330),(950,450),(1010,600),(1010,720),(930,640),(906,560),(880,600),(806,520),(790,460),(752,500),(684,420),(660,366),(624,384),(566,330),(490,318)], sharp: [0,8,9,10,11,12,13,14,15,16,17,18], k: 0.16).fill()
    white.setFill()
    blob([(540,150),(504,220),(500,300),(528,350),(572,318),(590,232)], sharp: [0]).fill()
    dark.setFill()
    dot(452, 436, 24); dot(276, 658, 13)
}

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    let scale = CGFloat(px) / 1024, t = NSAffineTransform()
    t.translateX(by: 0, yBy: CGFloat(px)); t.scaleX(by: scale, yBy: -scale); t.concat()
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186).addClip()
    // One layer, so the rounded edge is cut once and the background doesn't show around the horse.
    context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
    NSGradient(starting: color(0x22AE9E), ending: color(0x0D5C6B))!.draw(in: tile, angle: 90)
    drawHorse()
    context.cgContext.endTransparencyLayer()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
    try draw(s).write(to: set.appendingPathComponent("icon_\(s)x\(s).png"))
    try draw(s * 2).write(to: set.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
try draw(256).write(to: URL(fileURLWithPath: "docs/icon.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try p.run(); p.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(p.terminationStatus)
