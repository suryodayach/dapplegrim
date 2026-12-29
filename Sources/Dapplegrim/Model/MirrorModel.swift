import AppKit
import DapplegrimCore
import Observation

/// The phone's screen in a window of its own, with the mouse and keyboard passed on to it. Only with USB debugging on.
@MainActor @Observable
final class MirrorModel {
    enum State: Equatable { case off, starting, on, failed(String) }
    private(set) var state = State.off
    /// The size of the picture. It changes when the phone is turned.
    private(set) var size = CGSize.zero
    private(set) var serial: String?
    private(set) var name = "Phone"
    /// A word about what just happened, such as a screenshot that was copied.
    private(set) var note: String?
    @ObservationIgnored let display = MirrorDisplay()
    @ObservationIgnored var onResize: (CGSize) -> Void = { _ in }
    /// Where text copied on the phone goes, and where what is pasted there comes from. Tests use one of their own.
    @ObservationIgnored var clipboard = NSPasteboard.general
    @ObservationIgnored private var link: MirrorLink?
    /// Changes with every start and stop, so what is left of an earlier one is ignored.
    @ObservationIgnored private var run = UUID()
    @ObservationIgnored private var clearing: Task<Void, Never>?

    init() {
        display.send = { [weak self] in self?.link?.send($0) }
        display.pasteText = { [weak self] in self?.clipboard.string(forType: .string) }
    }

    func start(_ tools: any PhoneTools, serial: String, name: String, helper: URL) {
        stop()
        let id = UUID()
        run = id; self.serial = serial; self.name = name; state = .starting
        Task { [weak self] in
            do {
                let link = try await tools.mirror(helper: helper)
                guard let self, run == id else { link.close(); return }
                self.link = link
                // Pictures arrive on a thread of their own and are shown here in the order they came.
                link.start(packet: { [weak self] p in DispatchQueue.main.async { self?.take(p, id) } },
                           clipboard: { [weak self] text in DispatchQueue.main.async { self?.copied(text, id) } },
                           ended: { [weak self] error in DispatchQueue.main.async { self?.ended(error, id) } })
            } catch { if let self, run == id { state = .failed(error.localizedDescription) } }
        }
    }

    func stop() {
        run = UUID()
        link?.close(); link = nil
        display.reset()
        state = .off; serial = nil; size = .zero; note = nil
    }

    private func take(_ packet: MirrorPacket, _ id: UUID) {
        guard run == id else { return }
        if case .session(let width, let height) = packet {
            size = CGSize(width: width, height: height)
            onResize(size)
        }
        // A picture that can't be shown leaves the ones after it unreadable too, until the phone sends a whole one.
        if !display.show(packet) { link?.send(MirrorControl.fresh) }
        if case .frame = packet, state == .starting { state = .on }
    }

    /// Text that Copy or Cut in the mirror window picked up on the phone.
    private func copied(_ text: String, _ id: UUID) {
        guard run == id, !text.isEmpty else { return }
        clipboard.clearContents()
        clipboard.setString(text, forType: .string)
        say("Copied from the phone")
    }

    private func ended(_ error: Error?, _ id: UUID) {
        guard run == id else { return }
        link = nil
        state = .failed(error?.localizedDescription ?? MirrorError.ended.localizedDescription)
    }

    /// Shows a few words in the window for a moment.
    func say(_ words: String) {
        note = words
        clearing?.cancel()
        clearing = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            self?.note = nil
        }
    }

    // MARK: The phone's own buttons

    func press(_ key: Int32) { link?.send(MirrorControl.key(key, isDown: true)); link?.send(MirrorControl.key(key, isDown: false)) }
    func back() { link?.send(MirrorControl.back(isDown: true)); link?.send(MirrorControl.back(isDown: false)) }
    func home() { press(3) }
    func recents() { press(187) }
}
