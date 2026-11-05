import Foundation

/// Design mode (planning 315): a Facet client (the web's DESIGN view) currently wants design-token data from this
/// app. App-side design-token recorders install their hooks only while it is on and remove them when it turns off.
///
/// On = at least one core holds an unexpired design-mode lease (`setDesignMode {on: true, holder, ttlMs}`) **and** at
/// least one Facet control connection is alive. Leases are per holder (one per core process) because several cores
/// can share this device through one gateway connection: one core letting go must not switch it off for another
/// core's users. A core that dies without letting go is covered by its lease running out. The last connection
/// dropping turns it off and forgets every lease, so a reconnect does not revive it until a core asks again.
public enum FacetDesignMode {
    /// Posted on the main queue when design mode turns on / off; `userInfo[onKey]` is a `Bool`.
    public static let didChangeNotification = Notification.Name("FacetDesignModeDidChange")
    public static let onKey = "on"

    public static var isOn: Bool { state.snapshot.effective }

    private static let state = ConnectionBoundScreenCaptureBypassState(initialRequested: false) { on in
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: didChangeNotification, object: nil, userInfo: [onKey: on])
        }
    }

    private static let lock = NSLock()
    /// holder → expiry (`ProcessInfo.systemUptime`)
    private static var leases: [String: TimeInterval] = [:]
    private static var expiryGeneration = 0

    /// `setDesignMode` from core; returns whether design mode is now in effect.
    static func request(_ on: Bool, holder: String, ttlMs: Double) -> Bool {
        lock.lock()
        if on {
            leases[holder] = ProcessInfo.processInfo.systemUptime + max(ttlMs, 1) / 1000
        } else {
            leases.removeValue(forKey: holder)
        }
        lock.unlock()
        return sweep()
    }

    /// Drops expired leases and re-evaluates; returns whether design mode is in effect.
    @discardableResult
    static func sweep() -> Bool {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        leases = leases.filter { $0.value > now }
        let held = !leases.isEmpty
        let nextExpiry = leases.values.min().map { $0 - now }
        expiryGeneration += 1
        let generation = expiryGeneration
        lock.unlock()
        let effective = state.setRequested(held).effective
        if let nextExpiry {
            DispatchQueue.main.asyncAfter(deadline: .now() + nextExpiry) {
                lock.lock()
                let current = generation == expiryGeneration
                lock.unlock()
                if current { sweep() }
            }
        }
        return effective
    }

    static func reportConnection(source: String, connected: Bool) {
        let snapshot = state.setConnection(source: source, connected: connected)
        if snapshot.connectionCount == 0 && snapshot.requested {
            lock.lock()
            leases.removeAll()
            lock.unlock()
            state.setRequested(false)
        }
    }
}
