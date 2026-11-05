import XCTest
@testable import FacetSDK

final class DebugLeasesTests: XCTestCase {
    func testLeaseOwnershipExpiryAndBaselinePreservation() throws {
        let holder = String(repeating: "a", count: 64)
        let other = String(repeating: "b", count: 64)
        let key: [String: Any] = ["feature": "watcher", "holder": holder]
        AppAlertWatcher.shared.update(.disabled)
        defer {
            _ = try? DebugLeases.release(key)
            _ = try? DebugLeases.release(["feature": "watcher", "holder": other])
            AppAlertWatcher.shared.update(.disabled)
        }
        var request = key
        request["config"] = ["enabled": true, "rules": []]
        request["ttlMs"] = 300
        _ = try DebugLeases.set(request)
        XCTAssertTrue(AppAlertWatcher.shared.config.enabled)
        XCTAssertFalse(String(describing: DebugLeases.status()).contains(holder))
        var competitor = request
        competitor["holder"] = other
        XCTAssertThrowsError(try DebugLeases.set(competitor))
        XCTAssertThrowsError(try DebugLeases.release(["feature": "watcher", "holder": other]))
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertFalse(AppAlertWatcher.shared.config.enabled, "Expiry must work without an event-loop timer")
        XCTAssertFalse(DebugLeases.owned("watcher", holder: holder))
        request["ttlMs"] = 60000
        request["config"] = ["enabled": false, "rules": []]
        _ = try DebugLeases.set(request)
        AppAlertWatcher.shared.update(try AppAlertWatcherConfig.parse(["enabled": true, "rules": []]))
        XCTAssertFalse(AppAlertWatcher.shared.config.enabled, "Baseline writes cannot replace a live override")
        _ = try DebugLeases.release(key)
        XCTAssertTrue(AppAlertWatcher.shared.config.enabled, "Release exposes current baseline, not an obsolete snapshot")
        request["ttlMs"] = 60001
        XCTAssertThrowsError(try DebugLeases.set(request))
        XCTAssertFalse(DebugLeases.owned("watcher", holder: holder))
    }
}
