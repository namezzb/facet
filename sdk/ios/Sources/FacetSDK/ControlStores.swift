import Foundation

/**
 * 弹窗拦截开关。**一个布尔同时管权限请求与剪贴板读取**。
 *
 * 曾经是两个正交开关（`pasteboard` / `permissionPrompts`）。拆开没有产生过真实价值——
 * alert-policy 的两个预设从来都是两者同开或同关，没有任何调用方用过中间态——反而让
 * Web 多一行设置、让 partial 合并多一个分支、让意图层多一个维度要翻译。
 */
public struct PopupShieldConfig: Encodable, Equatable {
    public let enabled: Bool
}

public struct PopupShieldResponse: Encodable, Equatable {
    public let ok: Bool
    public let config: PopupShieldConfig
}

enum PopupShieldStore {
    /// 与 ObjC 侧 `kFacetPopupShieldEnabledKey` 必须同名。合并前的两个旧 key 不迁移
    /// （见 CLAUDE.md 开发阶段原则），旧设备上残留的值直接失效，等同未设置 = 放行。
    static let enabledKey = "com.facet.sdk.popupShield.enabled"

    static func get() -> PopupShieldConfig {
        let override = DebugLeases.popupOverride()
        return PopupShieldConfig(enabled: override >= 0 ? override == 1 : bool(forKey: enabledKey))
    }

    static func set(_ partial: [String: Any]) -> PopupShieldConfig {
        if let enabled = partial["enabled"] as? Bool {
            UserDefaults.standard.set(enabled, forKey: enabledKey)
        }
        applyRuntimeConfig()
        return get()
    }

    static func applyRuntimeConfig() {
        #if canImport(UIKit)
        FacetPopupShieldSetOverrideCallback { DebugLeases.popupOverride() }
        FacetPopupShieldApplyPersistedConfig()
        #endif
    }

    /// 未显式设置时的缺省值。
    ///
    /// planning/187 §1.5.4：由 `true`（默认拦截）改为 `false`（passthrough）。
    /// 原因是「默认拦截」与系统弹窗 watcher 的「自动同意」语义直接冲突——shield 在 API
    /// 调用点就把权限 deny 掉，弹窗根本不呈现，watcher 的同意类规则永远不命中，而现象是
    /// 「什么都没发生」，最难自查。改成 passthrough 后弹窗照常出现，策略由调用方显式选。
    ///
    /// 只影响「从未设置过」的设备；显式开启过的保持开启（不做迁移，见 CLAUDE.md 开发阶段原则）。
    /// 长会话 inspection 想要原来的免打扰行为，用 alert-policy 的 `inspection-stable` 预设显式取。
    private static func bool(forKey key: String) -> Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: key) == nil {
            return false
        }
        return defaults.bool(forKey: key)
    }
}
