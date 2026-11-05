import Foundation

#if canImport(UIKit)
import UIKit
#endif

enum ConnectionToastMode {
    case local
    case remote(host: String?)
}

/// toast 上的一个可点操作。
///
/// 带操作的 toast 停留时间要长一些：3 秒够读完三行字,但不够"看到按钮 → 决定 → 抬手点下去"。
struct ConnectionToastAction {
    let title: String
    let handler: () -> Void
}

/// 只有远程连接**接通时**才给断开按钮：
/// - 本地连接（USB/局域网直连）不经 relay,断开无从谈起,给了也是死键;
/// - 断开态的 toast 再给"断开"显然多余。
func connectionToastAction(connected: Bool, mode: ConnectionToastMode, title: String) -> ConnectionToastAction? {
    guard connected else { return nil }
    guard case .remote = mode else { return nil }
    return ConnectionToastAction(title: title) {}
}

/// toast 该不该接收触摸(planning/233 问题 7)。
///
/// **纯提示的一律不接**：`UIView` 默认 `isUserInteractionEnabled == true`,而 toast 被加在
/// key window 顶部安全区 +12pt、三行文案高约 68pt,实测占到 y≈139,正好压在首屏按钮上。
/// 症状是"点了没反应"且不抛错、无异常返回值,极难归因(外部工程为此白跑两轮用例)。
///
/// 判据是有没有操作按钮,而不是一律关掉——带按钮的 toast 本来就要能点。
/// 抽成纯函数是为了能单测:`present` 整个在 `#if canImport(UIKit)` 里,macOS 上跑不到。
func connectionToastShouldAcceptTouches(action: ConnectionToastAction?) -> Bool {
    action != nil
}

enum ConnectionToast {
    /// 带操作的 toast 的停留时间。远长于普通 toast 的 3 秒,但仍会自己消失——它终归是提示,
    /// 不是常驻控件,不能永远糊在业务画面上。
    static let actionableDurationSeconds: TimeInterval = 8.0
    static let plainDurationSeconds: TimeInterval = 3.0

    /// 整体关掉 toast 的开关(planning/233 问题 7)。
    ///
    /// 走 `UserDefaults`(自动读 `NSArgumentDomain`),所以自动化侧只要在拉起 App 时传
    /// `-FacetConnectionToastDisabled YES` 即可,**不需要重新构建被测 App**——
    /// 这正是自动化 harness 的用法(它们本来就在用启动参数切档位)。
    /// toast 对自动化只有干扰、没有价值:它会挡住首屏控件、还会在视图树里多出三行文案
    /// 参与文案选择器匹配。
    static var isDisabled: Bool {
        UserDefaults.standard.bool(forKey: "FacetConnectionToastDisabled")
    }

    static func show(connected: Bool, mode: ConnectionToastMode) {
        #if canImport(UIKit)
        let modeLabel: String
        let host: String?
        switch mode {
        case .local:
            modeLabel = "本地"
            host = nil
        case .remote(let remoteHost):
            modeLabel = "远程"
            host = remoteHost
        }

        let modelIdentifier = DeviceModel.identifier()
        let deviceName = DeviceModel.displayName(identifier: modelIdentifier, fallback: UIDevice.current.model)
        var lines = [
            "Facet \(modeLabel)连接\(connected ? "已接通" : "已断开")",
            "设备: \(deviceName)",
            "ID: \(StableDeviceId.get())"
        ]
        if let host, !host.isEmpty {
            lines.append("Server: \(host)")
        }

        // 远程接通时给一个"断开连接",语义与 Web 设备列表里的 disconnect 一致:
        // 停掉 relay 客户端并清掉持久化凭据,不会自己重连。
        var action = connectionToastAction(connected: connected, mode: mode, title: "断开连接")
        if action != nil {
            action = ConnectionToastAction(title: "断开连接") {
                RemoteConnectionManager.shared.disconnect()
            }
        }
        present(lines.joined(separator: "\n"), action: action)
        #endif
    }

    static func showRemoteFailure(host: String?) {
        #if canImport(UIKit)
        let modelIdentifier = DeviceModel.identifier()
        let deviceName = DeviceModel.displayName(identifier: modelIdentifier, fallback: UIDevice.current.model)
        present(remoteFailureMessage(
            deviceName: deviceName,
            stableDeviceId: StableDeviceId.get(),
            host: host
        ))
        #endif
    }

    static func remoteFailureMessage(
        deviceName: String,
        stableDeviceId: String,
        host: String?
    ) -> String {
        var lines = [
            "Facet 远程连接失败",
            "设备: \(deviceName)",
            "ID: \(stableDeviceId)"
        ]
        if let host, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Server: \(host)")
        }
        lines.append("请检查网络、企业 VPN 或二维码后重试")
        return lines.joined(separator: "\n")
    }

    #if canImport(UIKit)
    static func present(_ message: String, action: ConnectionToastAction? = nil, tag: Int = toastTag) {
        if isDisabled { return }
        DispatchQueue.main.async {
            guard let window = activeWindow() else { return }
            window.viewWithTag(tag)?.removeFromSuperview()

            let container = UIView()
            container.tag = tag
            container.translatesAutoresizingMaskIntoConstraints = false
            // planning/233 问题 7：**纯提示性的 toast 绝不能吃触摸**。
            //
            // `UIView` 默认 `isUserInteractionEnabled == true`,而这个 container 被加到
            // key window 顶部安全区 +12pt、三行文案高约 68pt,实测占到 y≈139 —— 正好压在
            // 首屏按钮上(外部工程的初始化按钮 y 123–167)。症状极难归因:动作发出去了、
            // 不抛错、返回值也没异常,只表现为"点了没反应",对方为此白跑了两轮用例。
            //
            // 判据见 `connectionToastShouldAcceptTouches`（抽成纯函数是为了能单测）。
            // 另两端天然没这个问题,因为它们用的是系统 toast(Android `Toast.makeText`
            // 自带 `FLAG_NOT_TOUCHABLE`、HarmonyOS `promptAction.showToast`),
            // 只有 iOS 这里是手搓 UIView。
            container.isUserInteractionEnabled = connectionToastShouldAcceptTouches(action: action)
            container.backgroundColor = UIColor.black.withAlphaComponent(0.82)
            container.layer.cornerRadius = 10
            container.layer.masksToBounds = true
            container.alpha = 0

            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.numberOfLines = 0
            label.font = UIFont.systemFont(ofSize: 13, weight: .medium)
            label.textColor = .white
            label.text = message

            let stack = UIStackView(arrangedSubviews: [label])
            stack.axis = .vertical
            stack.spacing = 8
            stack.alignment = .fill
            stack.translatesAutoresizingMaskIntoConstraints = false

            if let action {
                let button = UIButton(type: .system)
                button.translatesAutoresizingMaskIntoConstraints = false
                button.setTitle(action.title, for: .normal)
                button.setTitleColor(.white, for: .normal)
                button.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
                button.backgroundColor = UIColor(red: 0.85, green: 0.26, blue: 0.24, alpha: 1)
                button.layer.cornerRadius = 6
                button.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
                // UIButton 的闭包式 action(UIAction)要 iOS 14+,这里用 target-action 兜住 12/13。
                // target 必须被强引用,否则点下去时已经释放、事件丢进空处。
                let target = ToastActionTarget { [weak container] in
                    container?.removeFromSuperview()
                    ConnectionToast.actionTarget = nil
                    action.handler()
                }
                button.addTarget(target, action: #selector(ToastActionTarget.fire), for: .touchUpInside)
                ConnectionToast.actionTarget = target
                stack.addArrangedSubview(button)
                NSLayoutConstraint.activate([button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32)])
            } else {
                ConnectionToast.actionTarget = nil
            }

            // planning/335 P3：SDK 自己的提示不算「App 界面变了」。
            container.tag = ViewTreeChangeEmitter.sdkOverlayTag
            stack.tag = ViewTreeChangeEmitter.sdkOverlayTag
            container.addSubview(stack)
            window.addSubview(container)

            NSLayoutConstraint.activate([
                container.centerXAnchor.constraint(equalTo: window.centerXAnchor),
                container.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor, constant: 12),
                container.leadingAnchor.constraint(greaterThanOrEqualTo: window.leadingAnchor, constant: 16),
                container.trailingAnchor.constraint(lessThanOrEqualTo: window.trailingAnchor, constant: -16),
                stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
                stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
                stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
                stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
            ])

            let duration = action == nil ? plainDurationSeconds : actionableDurationSeconds
            UIView.animate(withDuration: 0.18) {
                container.alpha = 1
            }
            UIView.animate(withDuration: 0.2, delay: duration, options: [.curveEaseIn], animations: {
                container.alpha = 0
            }, completion: { _ in
                container.removeFromSuperview()
            })
        }
    }

    /// 持有按钮回调。UIButton 的 target 是 weak 引用,不留强引用的话闭包会先被释放。
    private static var actionTarget: ToastActionTarget?

    private static let toastTag = 0xC005E

    private static func activeWindow() -> UIWindow? {
        activeWindows().first { $0.isKeyWindow } ?? activeWindows().first
    }
    #endif
}

#if canImport(UIKit)
/// UIButton 只支持 target-action（闭包式 UIAction 要 iOS 14+），用它把闭包接进来。
private final class ToastActionTarget: NSObject {
    private let handler: () -> Void

    init(handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func fire() {
        handler()
    }
}
#endif
