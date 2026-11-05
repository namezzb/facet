import Foundation
import CoreFoundation

/// Process-local overrides. Read-time expiry is intentional: suspended Apps need no running timer.
/// The baseline configuration is never overwritten or persisted by a temporary lease.
enum DebugLeases {
    struct Entry {
        let holder: String
        let deadline: TimeInterval
        let wallDeadline: TimeInterval
        let config: [String: Any]
        let watcher: AppAlertWatcherConfig?
    }
    private static let lock = NSLock()
    private static var entries: [String: Entry] = [:]
    static var features: [String] {
        #if canImport(UIKit)
        return ["watcher", "popupShield"]
        #else
        return ["watcher"]
        #endif
    }

    private static func sweepLocked() {
        let now = ProcessInfo.processInfo.systemUptime
        let wall = Date().timeIntervalSince1970
        entries = entries.filter { $0.value.deadline > now && $0.value.wallDeadline > wall }
    }
    static func watcherOverride() -> AppAlertWatcherConfig? {
        lock.lock(); defer { lock.unlock() }; sweepLocked()
        return entries["watcher"]?.watcher
    }
    static func popupOverride() -> Int32 {
        lock.lock(); defer { lock.unlock() }; sweepLocked()
        guard let enabled = entries["popupShield"]?.config["enabled"] as? Bool else { return -1 }
        return enabled ? 1 : 0
    }
    static func owned(_ feature: String, holder: String) -> Bool {
        lock.lock(); defer { lock.unlock() }; sweepLocked()
        return entries[feature]?.holder == holder
    }
    static func status() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }; sweepLocked()
        let rows: [[String: Any]] = features.map { feature in
            guard let entry = entries[feature] else { return ["feature": feature, "active": false] }
            return ["feature": feature, "active": true, "config": entry.config,
                    "remainingMs": max(0, Int(min(entry.deadline - ProcessInfo.processInfo.systemUptime,
                                                  entry.wallDeadline - Date().timeIntervalSince1970) * 1000))]
        }
        return ["schema": "facet.debug-leases.v1", "leases": rows]
    }
    static func set(_ params: [String: Any]) throws -> [String: Any] {
        let (feature, holder) = try key(params)
        guard let ttl = params["ttlMs"] as? NSNumber, CFGetTypeID(ttl) != CFBooleanGetTypeID(),
              ttl.doubleValue.isFinite, ttl.doubleValue.rounded() == ttl.doubleValue,
              (1...60000).contains(ttl.doubleValue), let config = params["config"] as? [String: Any],
              let encoded = try? JSONSerialization.data(withJSONObject: config), encoded.count <= 65536 else {
            throw WatcherSelectorError.invalid("Expected config (<= 64 KiB), integer ttlMs 1..60000")
        }
        var watcher: AppAlertWatcherConfig?
        if feature == "watcher" {
            guard RequestHandler.strictBoolean(config["enabled"]) != nil,
                  let rules = config["rules"] as? [[String: Any]], rules.count <= 100,
                  config["gateOnCommand"] == nil || RequestHandler.strictBoolean(config["gateOnCommand"]) != nil else {
                throw WatcherSelectorError.invalid("watcher requires enabled boolean and rules array (<= 100)")
            }
            watcher = try AppAlertWatcherConfig.parse(config)
        } else {
            guard config.count == 1, RequestHandler.strictBoolean(config["enabled"]) != nil else {
                throw WatcherSelectorError.invalid("popupShield requires only enabled boolean")
            }
        }
        lock.lock(); sweepLocked()
        if let prior = entries[feature], prior.holder != holder {
            lock.unlock(); throw WatcherSelectorError.invalid("Debug feature is leased by another holder")
        }
        entries[feature] = Entry(holder: holder, deadline: ProcessInfo.processInfo.systemUptime + ttl.doubleValue / 1000,
                                wallDeadline: Date().timeIntervalSince1970 + ttl.doubleValue / 1000,
                                config: config, watcher: watcher)
        lock.unlock()
        if feature == "popupShield" { PopupShieldStore.applyRuntimeConfig() }
        return status()
    }
    static func release(_ params: [String: Any]) throws -> [String: Any] {
        let (feature, holder) = try key(params)
        lock.lock(); sweepLocked()
        if let prior = entries[feature], prior.holder != holder {
            lock.unlock(); throw WatcherSelectorError.invalid("Debug feature is leased by another holder")
        }
        entries.removeValue(forKey: feature); lock.unlock()
        return status()
    }
    private static func key(_ params: [String: Any]) throws -> (String, String) {
        guard let feature = params["feature"] as? String, features.contains(feature),
              let holder = params["holder"] as? String, holder.count == 64,
              holder.allSatisfy({ "0123456789abcdef".contains($0) }) else {
            throw WatcherSelectorError.invalid("Expected supported feature and opaque 64-hex holder")
        }
        return (feature, holder)
    }
}
