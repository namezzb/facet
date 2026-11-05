import Foundation

/// A collector's local IDs are only meaningful in its current engine epoch.
public final class CollectorNodeIds {
    private static let allocationLock = NSLock()
    private static var nextId = 0
    private let lock = NSLock()
    private var epoch: String?
    private var forward: [Int: Int] = [:]
    private var reverse: [Int: Int] = [:]
    public init() {}
    public func beginEpoch(_ value: String) {
        lock.lock(); defer { lock.unlock() }
        if epoch == value { return }
        forward.removeAll(); reverse.removeAll(); epoch = value
    }
    public func global(_ local: Int, expectedEpoch: String? = nil) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard epoch != nil, expectedEpoch == nil || expectedEpoch == epoch else { return nil }
        if let existing = forward[local] { return existing }
        Self.allocationLock.lock()
        Self.nextId += 1
        let id = Self.nextId
        Self.allocationLock.unlock()
        forward[local] = id; reverse[id] = local
        return id
    }
    public func local(_ global: Int) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return reverse[global]
    }
    public func resolve(_ global: Int) -> (local: Int, epoch: String)? {
        lock.lock(); defer { lock.unlock() }
        guard let local = reverse[global], let epoch else { return nil }
        return (local, epoch)
    }
    public func retain(_ localIds: Set<Int>) {
        lock.lock(); defer { lock.unlock() }
        for local in Array(forward.keys) where !localIds.contains(local) {
            if let id = forward.removeValue(forKey: local) { reverse.removeValue(forKey: id) }
        }
    }
    public func clear() {
        lock.lock(); defer { lock.unlock() }
        forward.removeAll(); reverse.removeAll(); epoch = nil
    }
}
