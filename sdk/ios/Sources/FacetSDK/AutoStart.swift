import Foundation

@objc(FacetAutoStart)
private class FacetAutoStartBridge: NSObject {
    @objc static func performAutoStart() {
        // Always start local mode (SDK is usable immediately).
        // If a persisted remote config exists, also try remote in parallel.
        // If remote connects within the timeout, it stops local mode.
        // If remote fails (timeout/unreachable), local mode keeps running.
        try? Facet.start()
        RemoteConnectionManager.shared.checkAndReconnect()
    }
}
