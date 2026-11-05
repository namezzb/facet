import Foundation

/// 触点可视化的**默认模式**。
///
/// Device drawing is opt-in. Missing mode must stay Web-only so a partial config cannot
/// unexpectedly add overlay views to the phone screen.
///
/// ⚠️ 这个值与 `packages/server/src/touch-visualizer/defaults.ts` 的
/// `configForDeviceOverlay(false)`（→ `mode: 'off'`）必须一致。三端 SDK 各有一份同名常量
/// （Android `TouchVisualizerPolicy.kt`、HarmonyOS `TouchVisualizerPolicy.ets`）——
/// 跨语言无法共享代码，所以靠「每端只有一处字面量 + 各自单测钉住」来防漂移。
/// 改默认值时四处一起改，漏一处就会出现「未推配置的窗口期」与「已推配置」行为分叉。
///
/// planning/243 §4.4：从前这个值是 `web-overlay`。那个名字描述的是**浏览器**在做什么，
/// 而这份配置只讲设备端画不画 —— 对 SDK 来说它与 `off` 完全同义，留着只会误导。
let touchVisualizerDefaultMode = "off"

/// 设备端绘制模式名。只有它才允许在设备屏幕上画。
let touchVisualizerDeviceOverlayMode = "sdk-overlay"

/// 这份配置是否要求**设备端**绘制。
func touchVisualizerUsesDeviceOverlay(_ config: [String: Any]) -> Bool {
    let enabled = config["enabled"] as? Bool ?? true
    let mode = config["mode"] as? String ?? touchVisualizerDefaultMode
    return enabled && mode == touchVisualizerDeviceOverlayMode
}

/// SDK 侧的内建缺省配置（进程内存态，**不持久化**：App 冷启即回到这里）。
func defaultTouchVisualizerConfig() -> [String: Any] {
    [
        "enabled": true,
        "mode": touchVisualizerDefaultMode,
        "appearance": ["opacity": 0.7],
        "sources": ["agent": ["color": "#3B82F6"]],
    ]
}
