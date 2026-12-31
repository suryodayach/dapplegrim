import AppKit
import DapplegrimCore
import SwiftUI

/// Only there while there is something to say: the horse running, or how a trip ended.
struct TransferStrip: View {
    let model: AppModel
    @State private var showsAll = false
    /// Opening a small file is over before a horse is worth showing.
    @State private var slowTrip: UUID?

    var body: some View {
        let queue = model.transfers
        Group {
            if let trip = queue.showing {
                let s = queue.status(trip), parts = queue.parts(trip)
                let isQuick = parts.allSatisfy { $0.kind == .open } && slowTrip != trip.id
                VStack(spacing: 4) {
                    if !isQuick {
                        if !trip.isAtRest {
                            HorseProgress(value: s.isOver ? 1 : s.fraction, isOver: trip.isFading).frame(height: HorseProgress.Lane.height).id(trip.id).padding(.top, 4)
                        }
                        row(trip, s, parts).padding(.horizontal, 16).padding(.top, trip.isAtRest ? 9 : 0).padding(.bottom, trip.isAtRest ? 9 : 10)
                    }
                }
                .task(id: Stage(trip: trip.id, isOver: s.isOver, isWaiting: s.isWaitingForMore)) { await finish(trip, s) }
            }
        }
        .foregroundStyle(.white).font(.system(size: 12, design: .rounded))
        .background(Color(nsColor: Brand.sidebar))
    }

    private struct Stage: Equatable { let trip: UUID, isOver: Bool, isWaiting: Bool }

    /// Lets the horse be seen running even when the copy took no time, then clears up.
    private func finish(_ trip: Trip, _ s: TripStatus) async {
        func pause(_ seconds: Double) async -> Bool { (try? await Task.sleep(for: .seconds(max(seconds, 0)))) != nil }
        if s.isWaitingForMore { if await pause(1.5) { trip.gaveUp = true }; return }
        guard s.isOver else { if await pause(0.6) { slowTrip = trip.id }; return }
        if !trip.isAtRest {
            guard await pause(1.1 - Date.now.timeIntervalSince(trip.started ?? .distantPast)) else { return }
            trip.isFading = true
            guard await pause(0.5) else { return }
            withAnimation(.easeOut(duration: 0.2)) { trip.isAtRest = true }
        }
        // Good news needn't stay. Anything else waits for an answer.
        if s.failed == 0, !trip.isStopped, await pause(5) { withAnimation(.easeOut(duration: 0.2)) { trip.isDismissed = true } }
    }

    @ViewBuilder private func row(_ trip: Trip, _ s: TripStatus, _ parts: [Transfer]) -> some View {
        let upload = parts.contains { $0.kind == .upload }, install = parts.contains { $0.kind == .install }
        let kind = install ? Transfer.Kind.install : upload ? .upload : parts.first?.kind ?? .download
        let verb = install ? "installed" : upload ? "sent" : kind == .screenshot || kind == .copy || kind == .logs ? "copied" : "saved"
        HStack(spacing: 8) {
            if !s.isOver {
                if s.count == 1, let t = parts.first { name(t.name) } else { showAll("\(min(s.count - s.active - remaining(s, parts) + 1, s.count)) of \(s.count) files") }
                quiet(trip.isStopped ? "Stopping" : s.detail(trip) ?? kind.heading).monospacedDigit()
                Spacer(minLength: 8)
                let others = model.transfers.all.count { $0.isActive && $0.trip !== trip }
                if others > 0 { showAll("\(others) more waiting") }
                if let p = s.fraction { Text(p.formatted(.percent.precision(.fractionLength(0)))).fontWeight(.bold).monospacedDigit() }
                close(s.count == 1 ? "Cancel" : "Stop all \(s.count) files") { model.transfers.stop(trip) }.disabled(trip.isStopped)
            } else if s.failed > 0 {
                symbol("exclamationmark.triangle.fill")
                let why = parts.lazy.compactMap { if case .failed(let w) = $0.state { w } else { nil } }.first ?? ""
                if s.count == 1 { name(parts[0].name) } else { showAll((s.done > 0 ? "\(s.done) \(verb), " : "") + "\(s.failed) failed") }
                quiet(why).help(why)
                Spacer(minLength: 8)
                Button("Retry") { model.transfers.retryFailed(trip) }.buttonStyle(BrandButton())
                close("Dismiss") { trip.isDismissed = true }
            } else if trip.isStopped {
                let removable = parts.count { $0.state == .done && $0.copy != nil }
                name("Stopped. \(s.done) of \(s.count) \(verb)")
                Spacer(minLength: 8)
                if removable > 0 {
                    Button(removable == 1 ? "Remove 1 file" : "Remove \(removable) files") { model.removeCopies(trip) }.buttonStyle(BrandButton(role: .quiet)).fixedSize()
                        .help(upload ? "Deletes the copies from the phone. Files that replaced an older one stay." : "Moves the copies to the Trash")
                }
                close("Keep") { trip.isDismissed = true }
            } else {
                symbol("checkmark.circle.fill")
                name(s.done == 1 ? parts.first { $0.state == .done }?.name ?? "" : "\(s.done) \(kind == .copy ? "items" : "files")")
                quiet(kind.outcome)
                Spacer(minLength: 8)
                let results = parts.filter { $0.state == .done }.compactMap(\.result)
                if !results.isEmpty { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(results) }.buttonStyle(BrandButton(role: .quiet)).fixedSize() }
                // The clipboard holds one picture, so only the newest can still become a file.
                else if parts.contains(where: model.tookScreenshot) {
                    Button(model.screenshot?.saved == nil ? "Save to Downloads" : "Show in Finder") { model.saveScreenshot() }.buttonStyle(BrandButton(role: .quiet)).fixedSize()
                }
                close("Dismiss") { trip.isDismissed = true }
            }
        }
    }

    /// Planned files that Finder hasn't asked for yet.
    private func remaining(_ s: TripStatus, _ parts: [Transfer]) -> Int { s.count - parts.count }

    private func symbol(_ n: String) -> some View { Image(systemName: n).foregroundStyle(Color(nsColor: Brand.orange)) }
    private func name(_ n: String) -> some View { Text(n).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).layoutPriority(1) }
    private func quiet(_ s: String) -> some View { Text(s).foregroundStyle(Color(nsColor: Brand.mist)).lineLimit(1) }
    private func close(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(title, systemImage: "xmark", action: run).labelStyle(.iconOnly).buttonStyle(.plain).help(title)
    }
    private func showAll(_ title: String) -> some View {
        Button(title) { showsAll = true }.buttonStyle(.plain).fontWeight(.semibold).fixedSize().help("Show every file")
            .popover(isPresented: $showsAll) { TransferList(model: model).frame(width: 340, height: 260) }
    }
}

/// Every file, one by one.
struct TransferList: View {
    let model: AppModel

    var body: some View {
        let hasFinished = model.transfers.all.contains { !$0.isActive }
        VStack(spacing: 0) {
            if hasFinished || model.transfers.all.count > 1 {
                HStack {
                    Text(model.transfers.activeCount > 0 ? "\(model.transfers.activeCount) in progress" : "Transfers").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if hasFinished { Button("Clear Finished") { model.transfers.clearFinished() }.controlSize(.small) }
                }.padding(.horizontal, 16).padding(.top, 8)
            }
            ScrollView {
                LazyVStack(spacing: 6) { ForEach(model.transfers.all.reversed()) { TransferRow(model: model, transfer: $0) } }
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
        }.background(Color(nsColor: Brand.strip))
    }
}

private struct TransferRow: View {
    let model: AppModel
    let transfer: Transfer

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(transfer.name).font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(1).truncationMode(.middle)
                status.font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if transfer.isActive {
                Button("Cancel", systemImage: "xmark.circle.fill") { model.transfers.cancel(transfer) }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            } else if case .failed = transfer.state {
                Button("Retry") { model.transfers.retry(transfer) }.controlSize(.small)
            } else if transfer.state == .done, let url = transfer.result {
                Button("Show in Finder", systemImage: "magnifyingglass") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.labelStyle(.iconOnly).buttonStyle(.plain)
            } else if model.tookScreenshot(transfer) {
                Button("Save to Downloads", systemImage: "arrow.down.circle") { model.saveScreenshot() }.labelStyle(.iconOnly).buttonStyle(.plain).help("Save to Downloads")
            }
        }
    }
    @ViewBuilder private var status: some View {
        switch transfer.state {
        case .running: Text(transfer.kind.heading + (transfer.progress.map { ", " + $0.formatted(.percent.precision(.fractionLength(0))) } ?? "")).monospacedDigit()
        case .failed(let why): Text(why).foregroundStyle(.red).lineLimit(2).help(why)
        case .waiting: Text("Waiting")
        case .cancelled: Text("Cancelled")
        case .done: Text(transfer.kind.outcome)
        }
    }

    private var icon: String {
        switch transfer.state {
        case .failed: "exclamationmark.triangle.fill"
        case .done: "checkmark.circle.fill"
        default: switch transfer.kind {
            case .download, .open: "arrow.down"
            case .copy: "doc.on.clipboard"
            case .upload: "arrow.up"
            case .install: "shippingbox"
            case .screenshot: "camera.viewfinder"
            case .logs: "text.alignleft"
            }
        }
    }
    private var color: Color {
        switch transfer.state { case .failed: .red; case .done: .green; default: .secondary }
    }
}
