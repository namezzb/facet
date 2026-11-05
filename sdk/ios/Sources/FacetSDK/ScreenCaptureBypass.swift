import Foundation
#if canImport(FacetSDKObjC)
import FacetSDKObjC
#endif

/// 跨本地 WS / remote relay 合成同一份防录屏绕过状态。
final class ConnectionBoundScreenCaptureBypassState {
    struct Snapshot: Equatable {
        let requested: Bool
        let effective: Bool
        let connectionCount: Int
    }

    private let lock = NSLock()
    private var connectedSources = Set<String>()
    private var requested: Bool
    private var effective = false
    private let onEffectiveChange: (Bool) -> Void

    init(initialRequested: Bool = true, onEffectiveChange: @escaping (Bool) -> Void) {
        requested = initialRequested
        self.onEffectiveChange = onEffectiveChange
    }

    @discardableResult
    func setConnection(source: String, connected: Bool) -> Snapshot {
        precondition(!source.isEmpty, "connection source must not be empty")
        return mutate {
            if connected { connectedSources.insert(source) }
            else { connectedSources.remove(source) }
        }
    }

    @discardableResult
    func setRequested(_ enabled: Bool) -> Snapshot {
        mutate { requested = enabled }
    }

    var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshotLocked()
    }

    private func mutate(_ body: () -> Void) -> Snapshot {
        lock.lock()
        body()
        let next = requested && !connectedSources.isEmpty
        let changed = next != effective
        effective = next
        let result = snapshotLocked()
        lock.unlock()
        // 不在锁里调用平台 bridge：它会同步发 Notification，宿主 observer 可能重入 SDK。
        if changed { onEffectiveChange(next) }
        return result
    }

    private func snapshotLocked() -> Snapshot {
        Snapshot(
            requested: requested,
            effective: effective,
            connectionCount: connectedSources.count
        )
    }
}

enum ScreenCaptureBypassController {
    private static let state = ConnectionBoundScreenCaptureBypassState { enabled in
        #if canImport(FacetSDKObjC)
        FacetScreenCaptureBypassSetEnabled(enabled)
        #endif
    }

    static var enabled: Bool { state.snapshot.effective }

    /// 只给单测用：让「进来时全局是干净的」成为可断言的前置条件，而不是靠后面的断言反推。
    static var snapshotForTesting: ConnectionBoundScreenCaptureBypassState.Snapshot { state.snapshot }

    @discardableResult
    static func setRequested(_ enabled: Bool) -> ConnectionBoundScreenCaptureBypassState.Snapshot {
        let snapshot = state.setRequested(enabled)
        EventStore.shared.record("facet.screenCaptureBypass.requested", params: [
            "requested": snapshot.requested,
            "enabled": snapshot.effective,
            "connectionCount": snapshot.connectionCount,
        ])
        return snapshot
    }

    static func reportConnection(source: String, connected: Bool) {
        let snapshot = state.setConnection(source: source, connected: connected)
        EventStore.shared.record("facet.screenCaptureBypass.connectionChanged", params: [
            "source": source,
            "connected": connected,
            "requested": snapshot.requested,
            "enabled": snapshot.effective,
            "connectionCount": snapshot.connectionCount,
        ])
    }

    /// ObjC bridge 的真实过滤函数，供 iOS Simulator 单测验证，不复制一份 Swift 判据。
    static func filterLegacyCapturedValue(_ original: Bool) -> Bool {
        #if canImport(FacetSDKObjC)
        return FacetScreenCaptureBypassFilterCapturedValue(original)
        #else
        return original
        #endif
    }

    static func filterSceneCaptureState(_ original: Int) -> Int {
        #if canImport(FacetSDKObjC)
        return FacetScreenCaptureBypassFilterSceneCaptureState(original)
        #else
        return original
        #endif
    }
}
