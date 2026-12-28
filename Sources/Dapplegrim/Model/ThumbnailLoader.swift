import AppKit
import DapplegrimCore

/// Pictures by key, up to a total size. The least recently used go first.
/// NSCache isn't used because macOS sometimes makes it drop everything the moment it is stored.
struct PictureCache {
    let limit: Int
    private var entries: [String: (image: NSImage, cost: Int, used: Int)] = [:]
    private var clock = 0
    private(set) var total = 0

    init(limit: Int) { self.limit = limit }

    mutating func get(_ key: String) -> NSImage? {
        guard entries[key] != nil else { return nil }
        clock += 1
        entries[key]!.used = clock
        return entries[key]!.image
    }

    mutating func set(_ key: String, _ image: NSImage, cost: Int) {
        clock += 1
        total += cost - (entries[key]?.cost ?? 0)
        entries[key] = (image, cost, clock)
        guard total > limit else { return }
        // Makes some room to spare, so this doesn't happen for every new picture.
        for (old, e) in entries.sorted(by: { $0.value.used < $1.value.used }) where total > limit * 3 / 4 && old != key {
            entries[old] = nil; total -= e.cost
        }
    }
}

/// Loads pictures for photos and videos, a few at a time, newest request first
/// so whatever has just scrolled into view wins. Kept in memory only.
@MainActor
final class ThumbnailLoader {
    static let maxPixel = 480
    private var cache = PictureCache(limit: 200 << 20)
    /// A busy phone can fail once, so each file gets a second try.
    private var failures: [String: Int] = [:]
    private var ids: [String: Task<[String: Int], Never>] = [:]
    private var slots = 4
    private var waiting: [(id: UUID, resume: CheckedContinuation<Bool, Never>)] = []
    private let devices: DeviceStore
    private var asked = 0, loaded = 0, lastError: String?

    /// What has happened so far, for a test to report when a picture never arrives.
    var summary: String {
        "asked \(asked), loaded \(loaded), empty \(failures.values.reduce(0, +)), free slots \(slots), waiting \(waiting.count), last error \(lastError ?? "none")"
    }

    init(devices: DeviceStore) { self.devices = devices }

    /// Forgets phone-specific state when the phone changes or a folder is refreshed.
    func reset() { failures = [:]; ids = [:] }

    /// New files in a folder have ids the earlier lookup did not include.
    func forgetIDs(_ serial: String, _ dir: String) { ids[serial + dir] = nil }

    private func key(_ i: RemoteItem) -> String { "\(i.serial)|\(i.file.path)|\(i.file.size)|\(i.file.modified.timeIntervalSince1970)" }
    func cached(_ i: RemoteItem) -> NSImage? { cache.get(key(i)) }

    func load(_ item: RemoteItem) async -> NSImage? {
        guard item.file.kind == .image || item.file.kind == .video else { return nil }
        asked += 1
        let key = key(item)
        if let hit = cached(item) { return hit }
        guard failures[key, default: 0] < 2, let phone = devices.reach(item.serial)?.files, await acquire() else { return nil }
        defer { release() }
        if let hit = cached(item) { return hit }
        let dir = (item.file.path as NSString).deletingLastPathComponent
        do {
            let t = try await phone.thumbnail(item.file, maxPixel: Self.maxPixel) { [weak self] in
                await self?.mediaID(item, dir, phone)
            }
            guard let image = t?.image else { failures[key, default: 0] += 1; return nil }
            let picture = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            cache.set(key, picture, cost: image.bytesPerRow * image.height)
            loaded += 1
            return picture
        } catch { lastError = "\(error)"; return nil }
    }

    /// One media library lookup per folder, shared by every file in it.
    private func mediaID(_ item: RemoteItem, _ dir: String, _ phone: any PhoneFiles) async -> Int? {
        let key = item.serial + dir
        let task = ids[key] ?? Task { (try? await phone.mediaIDs(directory: dir)) ?? [:] }
        ids[key] = task
        return await task.value[item.file.name]
    }

    /// Waits for a free slot. Returns false if the request was cancelled first.
    private func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if slots > 0 { slots -= 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                if Task.isCancelled { c.resume(returning: false) } else { waiting.append((id, c)) }
            }
        } onCancel: {
            Task { @MainActor in
                if let i = self.waiting.firstIndex(where: { $0.id == id }) { self.waiting.remove(at: i).resume.resume(returning: false) }
            }
        }
    }

    private func release() {
        if let next = waiting.popLast() { next.resume.resume(returning: true) } else { slots += 1 }
    }
}
