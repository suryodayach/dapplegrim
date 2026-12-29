import AppKit
import AVFoundation
import DapplegrimCore
import SwiftUI

/// Shows the phone's screen and passes the mouse and keyboard on to the phone.
final class MirrorDisplay: NSView {
    var send: (Data) -> Void = { _ in }
    /// The text on the Mac's clipboard, for Paste.
    var pasteText: () -> String? = { nil }
    private let video = AVSampleBufferDisplayLayer()
    private var format: CMVideoFormatDescription?
    private var size = CGSize.zero
    /// Nothing can be shown until a whole picture arrives: the ones between only say what changed.
    private var needsKey = true
    private var isTouching = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = .black
        video.videoGravity = .resizeAspect
        layer?.addSublayer(video)
        setAccessibilityLabel("Phone screen")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        video.frame = bounds
        CATransaction.commit()
    }

    func reset() {
        video.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        format = nil; needsKey = true; size = .zero; isTouching = false
    }

    /// Returns false when a picture could not be shown, and a whole new one is needed from the phone.
    func show(_ packet: MirrorPacket) -> Bool {
        switch packet {
        case .session(let width, let height):
            size = CGSize(width: width, height: height); needsKey = true
        case .config(let data):
            format = Self.format(H264.units(data)); needsKey = true
            return format != nil
        case .frame(let data, let pts, let isKey):
            guard let format else { return false }
            if needsKey, !isKey { return true }
            let renderer = video.sampleBufferRenderer
            if renderer.status == .failed { renderer.flush(); needsKey = true; return false }
            guard let sample = Self.sample(H264.lengthPrefixed(data), pts, format) else { needsKey = true; return false }
            needsKey = false
            renderer.enqueue(sample)
        }
        return true
    }

    private static func format(_ units: [Data]) -> CMVideoFormatDescription? {
        guard let sps = units.first(where: { H264.kind($0) == 7 }), let pps = units.first(where: { H264.kind($0) == 8 }) else { return nil }
        var made: CMVideoFormatDescription?
        sps.withUnsafeBytes { (s: UnsafeRawBufferPointer) in
            pps.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                let sets = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
                _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: sets,
                                                                        parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4, formatDescriptionOut: &made)
            }
        }
        return made
    }

    private static func sample(_ picture: Data, _ pts: Int64, _ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        guard !picture.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: picture.count, blockAllocator: kCFAllocatorDefault,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: picture.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block, picture.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: picture.count) }) == noErr else { return nil }
        var sample: CMSampleBuffer?, length = picture.count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: pts, timescale: 1_000_000), decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &length, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        // Shown as soon as it is here. Waiting for its turn on a clock would only add delay.
        if let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(all) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(all, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }

    // MARK: Mouse

    /// Where a point of the view is on the phone's picture, which is shown whole and centred. Nil outside it, unless `held`.
    static func place(_ p: CGPoint, in bounds: CGRect, picture: CGSize, held: Bool = false) -> MirrorControl.Place? {
        guard picture.width > 0, picture.height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(bounds.width / picture.width, bounds.height / picture.height)
        let shown = CGSize(width: picture.width * scale, height: picture.height * scale)
        // The view counts up from the bottom, the phone down from the top.
        let x = (p.x - (bounds.width - shown.width) / 2) / scale, y = ((bounds.height + shown.height) / 2 - p.y) / scale
        guard held || (x >= 0 && y >= 0 && x < picture.width && y < picture.height) else { return nil }
        return .init(x: Int(min(max(x, 0), picture.width - 1)), y: Int(min(max(y, 0), picture.height - 1)), width: Int(picture.width), height: Int(picture.height))
    }
    private func place(_ e: NSEvent, held: Bool = false) -> MirrorControl.Place? { Self.place(convert(e.locationInWindow, from: nil), in: bounds, picture: size, held: held) }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let p = place(e) else { return }
        isTouching = true
        send(MirrorControl.touch(.down, at: p))
    }
    override func mouseDragged(with e: NSEvent) { if isTouching, let p = place(e, held: true) { send(MirrorControl.touch(.move, at: p)) } }
    override func mouseUp(with e: NSEvent) {
        guard isTouching, let p = place(e, held: true) else { return }
        isTouching = false
        send(MirrorControl.touch(.up, at: p))
    }
    /// The other button goes back, as it does in scrcpy.
    override func rightMouseDown(with e: NSEvent) { send(MirrorControl.back(isDown: true)) }
    override func rightMouseUp(with e: NSEvent) { send(MirrorControl.back(isDown: false)) }
    override func scrollWheel(with e: NSEvent) {
        guard let p = place(e) else { return }
        // A trackpad reports points, a wheel notches.
        let unit = e.hasPreciseScrollingDeltas ? 12.0 : 1
        if e.scrollingDeltaX != 0 || e.scrollingDeltaY != 0 { send(MirrorControl.scroll(at: p, dx: e.scrollingDeltaX / unit, dy: e.scrollingDeltaY / unit)) }
    }

    // MARK: Keyboard

    /// Mac key codes for keys that are no letters, and what Android calls them.
    private static let keys: [UInt16: Int32] = [36: 66, 76: 66, 51: 67, 117: 112, 48: 61, 53: 111, 123: 21, 124: 22, 125: 20, 126: 19, 115: 122, 119: 123, 116: 92, 121: 93]
    private static let shift: Int32 = 0x41, control: Int32 = 0x3000

    override func keyDown(with e: NSEvent) {
        if let key = Self.keys[e.keyCode] { send(MirrorControl.key(key, isDown: true, meta: e.modifierFlags.contains(.shift) ? Self.shift : 0, repeats: e.isARepeat ? 1 : 0)); return }
        guard e.modifierFlags.isDisjoint(with: [.command, .control]), let text = e.characters, !text.isEmpty,
              text.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) else { return }
        send(MirrorControl.text(text))
    }
    override func keyUp(with e: NSEvent) {
        if let key = Self.keys[e.keyCode] { send(MirrorControl.key(key, isDown: false, meta: e.modifierFlags.contains(.shift) ? Self.shift : 0)) }
    }

    /// Edit → Copy and Cut press the same on the phone, which sends back what it picked up. Paste hands over the Mac's text.
    @objc func copy(_ sender: Any?) { send(MirrorControl.copy()) }
    @objc func cut(_ sender: Any?) { send(MirrorControl.copy(cut: true)) }
    @objc func paste(_ sender: Any?) { if let text = pasteText(), !text.isEmpty { send(MirrorControl.paste(text)) } }
    override func selectAll(_ sender: Any?) {
        send(MirrorControl.key(29, isDown: true, meta: Self.control)); send(MirrorControl.key(29, isDown: false, meta: Self.control))
    }
}

private struct MirrorSurface: NSViewRepresentable {
    let display: MirrorDisplay
    func makeNSView(context: Context) -> MirrorDisplay { display }
    func updateNSView(_ v: MirrorDisplay, context: Context) {}
}

/// The phone's screen, and under it the phone's own buttons and the screenshot.
struct MirrorScreen: View {
    static let bar: CGFloat = 46
    let model: AppModel

    var body: some View {
        let mirror = model.mirror
        VStack(spacing: 0) {
            ZStack {
                MirrorSurface(display: mirror.display)
                switch mirror.state {
                case .starting: VStack(spacing: 10) { ProgressView(); Text("Asking the phone for its screen…") }.foregroundStyle(.white)
                case .failed(let why):
                    VStack(spacing: 12) {
                        Text(why).multilineTextAlignment(.center).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                        Button("Try Again") { model.mirrorPhone() }.buttonStyle(BrandButton())
                    }.padding(24)
                case .on, .off: EmptyView()
                }
            }
            HStack(spacing: 2) {
                button("Back", "chevron.backward") { mirror.back() }
                button("Home", "circle") { mirror.home() }
                button("Recent Apps", "square") { mirror.recents() }
                Spacer(minLength: 6)
                if let note = mirror.note { Text(note).font(.system(size: 12, design: .rounded)).foregroundStyle(Color(nsColor: Brand.mist)).lineLimit(1).padding(.trailing, 4) }
                button("Copy Screenshot to the Clipboard", "camera.viewfinder") {
                    mirror.say("Copying…")
                    model.takeScreenshot { mirror.say($0 == nil ? "Copied. Paste it anywhere." : "The screenshot couldn’t be copied") }
                }
            }
            .padding(.horizontal, 10).frame(height: Self.bar).background(Color(nsColor: Brand.sidebar))
            .disabled(mirror.state != .on)
        }
        .background(.black).environment(\.colorScheme, .dark)
    }

    private func button(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).frame(width: 40, height: 32).contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

final class MirrorWindow: NSWindow {}

/// The mirror window: made when first asked for, sized to the phone's picture, and the end of the mirroring when closed.
@MainActor
final class MirrorWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var window: MirrorWindow?

    init(_ model: AppModel) {
        self.model = model
        super.init()
        model.mirror.onResize = { [weak self] in self?.fit($0) }
    }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: MirrorScreen(model: model))
            host.sceneBridgingOptions = []
            let w = MirrorWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.backgroundColor = .black
            w.setContentSize(NSSize(width: 360, height: 760 + MirrorScreen.bar))
            w.contentMinSize = NSSize(width: 220, height: 300)
            w.delegate = self
            w.center()
            window = w
        }
        window?.title = model.mirror.name
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(model.mirror.display)
    }

    /// As large as the screen allows, in the shape of the phone's picture. Turning the phone turns the window.
    private func fit(_ picture: CGSize) {
        guard let window, picture.width > 0, picture.height > 0, let room = (window.screen ?? NSScreen.main)?.visibleFrame.size else { return }
        let scale = min(min(room.height - 80 - MirrorScreen.bar, 860) / picture.height, min(room.width - 80, 1280) / picture.width)
        let top = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        window.setContentSize(NSSize(width: (picture.width * scale).rounded(), height: (picture.height * scale).rounded() + MirrorScreen.bar))
        window.setFrameTopLeftPoint(top)
    }

    func windowWillClose(_ n: Notification) { model.mirror.stop() }
}
