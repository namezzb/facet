import Foundation

#if canImport(UIKit)
import UIKit

/// 台前调度下 `UIScene.activationState` 会说谎，这里记下**事件事实**来纠正它。
///
/// 2026-09-18 iPad Air 5 / iPadOS 26.6.1 真机实测（DemoFacet 单 scene，截图对照）：
/// 按 Home 把 App 收进侧栏后，`UIScene.didEnterBackgroundNotification` **触发了**，
/// 但随后 `activationState` 稳定停在 `.foregroundActive`（连读三次一致，不是抖动）。
/// 于是同一个 SDK 的两条上报路径互相矛盾：事件驱动的 lifecycle 报 background（与屏幕一致），
/// 实时读 activationState 的报 foregroundActive（与屏幕矛盾）。
///
/// 后果有三个，都不是小事：服务端据此判断「这棵树是不是当前屏幕」会判错；
/// `suspendForBackground()` 被 `facetHasForegroundScene()` 挡住、于是侧栏里的 App
/// 死占着监听端口不放，另一个装了 SDK 的 App 再也接不进来；快照里「这棵树不是当前屏幕」
/// 因此没有可信来源。
///
/// 所以判据改成：**收到过 didEnterBackground 且之后没再激活的 scene，一律按后台处理**，
/// 不管 `activationState` 怎么说。按 scene 记而不是按进程记 —— 多窗口 App 完全可能
/// 一个 scene 在侧栏、另一个还在主舞台，一刀切会把活着的那个也判死。
///
/// 没装观察者时集合为空，所有判据退回原样：这层只做减法，不会凭空把前台判成后台。
enum FacetSceneLifecycleFacts {
    private static let lock = NSLock()
    private static var installed = false
    private static var shelved = Set<ObjectIdentifier>()

    /// 幂等。由 `Facet.installLifecycleObservers()` 在启动时调一次。
    static func install() {
        lock.lock()
        if installed {
            lock.unlock()
            return
        }
        installed = true
        lock.unlock()

        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIScene.didEnterBackgroundNotification, object: nil, queue: nil) { note in
            guard let scene = note.object as? UIScene else { return }
            mutate { $0.insert(ObjectIdentifier(scene)) }
        }
        // 回到前台的两个入口都要清：didActivate 是拿回焦点，willEnterForeground 是从后台回来
        // 但还没激活（侧栏里被点回主舞台走的就是这条）。少清一个，App 会永远停在"后台"。
        for name in [UIScene.didActivateNotification, UIScene.willEnterForegroundNotification] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { note in
                guard let scene = note.object as? UIScene else { return }
                mutate { $0.remove(ObjectIdentifier(scene)) }
            }
        }
        _ = center.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: nil) { note in
            guard let scene = note.object as? UIScene else { return }
            mutate { $0.remove(ObjectIdentifier(scene)) }
        }
    }

    /// 这个 scene 是否「事件上已经进过后台且没回来」。
    static func isShelved(_ scene: UIScene) -> Bool { isShelved(ObjectIdentifier(scene)) }

    /// 以身份为键的那一层。单测里没有宿主 App、`connectedScenes` 是空的，
    /// 造不出 UIScene，所以事实表的读写必须能脱开 UIScene 单独验。
    static func isShelved(_ id: ObjectIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return shelved.contains(id)
    }

    static func markShelved(_ id: ObjectIdentifier, _ value: Bool) {
        mutate {
            if value { $0.insert(id) } else { $0.remove(id) }
        }
    }

    /// 测试用：清空事实表。
    static func resetForTests() {
        mutate { $0.removeAll() }
    }

    private static func mutate(_ body: (inout Set<ObjectIdentifier>) -> Void) {
        lock.lock()
        body(&shelved)
        lock.unlock()
    }
}

/// scene 的**有效**激活状态：`activationState` 经事件事实纠正后的结果。
///
/// 这是本文件里所有判据的唯一入口——散着各读各的 `activationState` 正是上面那条实测
/// 能同时打穿三处的原因。
func facetEffectiveActivationState(_ scene: UIScene) -> UIScene.ActivationState {
    facetEffectiveActivationState(scene.activationState, shelved: FacetSceneLifecycleFacts.isShelved(scene))
}

/// 纠正本身：**事件事实优先**。shelved=false 时原样透传——这层只做减法。
func facetEffectiveActivationState(
    _ raw: UIScene.ActivationState,
    shelved: Bool,
) -> UIScene.ActivationState {
    shelved ? .background : raw
}

/// Returns the scene state that represents the app's current UI lifecycle.
///
/// `UIApplication.applicationState` is process-wide and does not distinguish an
/// active iPad scene from another scene that is visible but inactive. Facet
/// operates on windows, so lifecycle state must come from UIScene as well.
func facetSceneStateName() -> String {
    facetSceneStateName(from: UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .map(facetEffectiveActivationState))
}

/// 纯判据，便于单测（测试 bundle 没有宿主 App，`connectedScenes` 恒为空）。
func facetSceneStateName(from states: [UIScene.ActivationState]) -> String {
    if states.contains(.foregroundActive) { return "active" }
    if states.contains(.foregroundInactive) { return "inactive" }
    if states.contains(.background) { return "background" }
    return "unknown"
}

func facetSnapshotAppState() -> String {
    facetSceneStateName() == "background" ? "background" : "foreground"
}

func facetActiveWindowScene() -> UIWindowScene? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return scenes.first(where: { facetEffectiveActivationState($0) == .foregroundActive })
        ?? scenes.first(where: { facetEffectiveActivationState($0) == .foregroundInactive })
        ?? scenes.first
}

func facetHasForegroundScene() -> Bool {
    facetHasForegroundScene(from: UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .map(facetEffectiveActivationState))
}

/// 纯判据，同 `facetSceneStateName(from:)`。
func facetHasForegroundScene(from states: [UIScene.ActivationState]) -> Bool {
    states.contains { $0 == .foregroundActive || $0 == .foregroundInactive }
}
#else

func facetSceneStateName() -> String { "unknown" }
func facetSnapshotAppState() -> String { "foreground" }
func facetHasForegroundScene() -> Bool { false }

#endif
