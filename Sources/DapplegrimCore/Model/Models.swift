import Foundation

public enum ADBError: LocalizedError, Equatable {
    case adbNotFound
    case timedOut
    case locked
    case alreadyExists(String)
    case invalidName(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .adbNotFound: "adb was not found. Install Android platform-tools, or choose adb in Settings."
        case .timedOut: "The phone did not respond in time."
        case .locked: "Unlock the phone to see its files."
        case .alreadyExists(let n): "“\(n)” already exists."
        case .invalidName(let n): "“\(n)” is not a valid name."
        case .failed(let m): m
        }
    }
}

public struct StorageSpace: Hashable, Sendable {
    public let total: Int64, free: Int64
    /// Nil for numbers that can't be right.
    public init?(total: Int64, free: Int64) {
        guard total > 0, free >= 0, free <= total else { return nil }
        self.total = total; self.free = free
    }
    public var used: Double { 1 - Double(free) / Double(total) }
}

public struct Device: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable { case ready, unauthorized, offline, other(String) }
    public let serial: String
    public let state: State
    public let model: String?
    public var id: String { serial }
    public init(serial: String, state: State, model: String?) { self.serial = serial; self.state = state; self.model = model }
    public var name: String { model?.replacingOccurrences(of: "_", with: " ") ?? serial }
}

public struct RemoteFile: Identifiable, Hashable, Sendable {
    public let path: String
    public let isDirectory: Bool
    public let size: Int64
    public let modified: Date
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }

    public init(path: String, isDirectory: Bool, size: Int64, modified: Date) {
        self.path = path; self.isDirectory = isDirectory; self.size = size; self.modified = modified
    }
}

/// Which identity file commands run as on the phone.
public enum Scope: Hashable, Sendable {
    case shared
    /// The private storage of a debuggable app, reached through `run-as`.
    case app(String)
}
