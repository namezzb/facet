import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum InterfaceOrientation {
    static func name(rawValue: Int) -> String? {
        switch rawValue {
        case 1: return "portrait"
        case 2: return "portraitUpsideDown"
        case 3: return "landscapeLeft"
        case 4: return "landscapeRight"
        default: return nil
        }
    }

    /// 窗口 x 轴映射到屏幕固定竖屏坐标系后的方向，直接反映当前界面的真实旋转。
    /// UIWindowScene.interfaceOrientation 在同一 scene 内做 180° geometry update 时可能暂时
    /// 保留旧值；这个基向量不会丢失左右方向，也不受窗口尺寸/Stage Manager 偏移影响。
    static func name(fixedScreenXAxisX x: Double, y: Double) -> String? {
        guard x.isFinite, y.isFinite else { return nil }
        let magnitude = max(abs(x), abs(y))
        guard magnitude >= 0.5 else { return nil }
        if abs(x) >= abs(y) {
            return x >= 0 ? "portrait" : "portraitUpsideDown"
        }
        return y < 0 ? "landscapeLeft" : "landscapeRight"
    }

    /// 把 fixed/natural portrait 屏幕坐标里的窗口 rect 投影到当前界面方向的整屏坐标。
    /// 这既交换横屏宽高，也旋转窗口 origin，因此 Stage Manager / Split View 的真实偏移
    /// 不会像“只交换 width/height”那样丢失或落到错误边缘。
    static func screenRect(
        fromFixed rect: CGRect,
        fixedBounds: CGRect,
        orientation: String
    ) -> CGRect {
        let x = rect.minX - fixedBounds.minX
        let y = rect.minY - fixedBounds.minY
        let width = rect.width
        let height = rect.height
        let screenWidth = fixedBounds.width
        let screenHeight = fixedBounds.height

        switch orientation {
        case "portraitUpsideDown":
            return CGRect(
                x: screenWidth - x - width,
                y: screenHeight - y - height,
                width: width,
                height: height
            )
        case "landscapeLeft":
            return CGRect(
                x: screenHeight - y - height,
                y: x,
                width: height,
                height: width
            )
        case "landscapeRight":
            return CGRect(
                x: y,
                y: screenWidth - x - width,
                width: height,
                height: width
            )
        default:
            return CGRect(x: x, y: y, width: width, height: height)
        }
    }

    /// `screenRect(fromFixed:)` 对一个点的逆：当前界面方向的整屏坐标 → fixed/natural portrait 坐标。
    static func fixedPoint(
        fromScreen point: CGPoint,
        fixedBounds: CGRect,
        orientation: String
    ) -> CGPoint {
        let screenWidth = fixedBounds.width
        let screenHeight = fixedBounds.height
        let local: CGPoint
        switch orientation {
        case "portraitUpsideDown":
            local = CGPoint(x: screenWidth - point.x, y: screenHeight - point.y)
        case "landscapeLeft":
            local = CGPoint(x: point.y, y: screenHeight - point.x)
        case "landscapeRight":
            local = CGPoint(x: screenWidth - point.y, y: point.x)
        default:
            local = point
        }
        return CGPoint(x: local.x + fixedBounds.minX, y: local.y + fixedBounds.minY)
    }

    #if canImport(UIKit)
    static func name(for window: UIWindow) -> String? {
        let fixed = window.screen.fixedCoordinateSpace
        let origin = window.convert(CGPoint.zero, to: fixed)
        let xAxis = window.convert(CGPoint(x: 1, y: 0), to: fixed)
        return name(
            fixedScreenXAxisX: Double(xAxis.x - origin.x),
            y: Double(xAxis.y - origin.y)
        )
    }

    /// 把 window 坐标里的一个点投影到**整屏**坐标（与 `screenRect` 同一套口径）。
    ///
    /// 为什么需要：`UITouch.location(in: nil)` 给的是**所属 window** 的坐标，而 core 与
    /// `InputCommand` 说的一直是整屏逻辑坐标。App 全屏时两者恰好相等，所以这个差一直没
    /// 露面；一旦 App 不占满屏——iPhone Duo 展开后没适配的 App 被系统塞进 375×667 的居中
    /// 兼容窗口、iPad 台前调度 / Split View 也一样——就差一个窗口原点。2026-09-21 在
    /// 323 Duo 上实测：注入屏幕 (540, 260)，SDK 回报 (251.66, 259.22)，正好差
    /// (951−375)/2 = 288，于是 LiveView 把这一笔画到了左边黑边上。
    ///
    /// 复用 `screenRect` 而不是自己再算一遍旋转：零尺寸 rect 的 origin 就是投影后的点，
    /// 这样它与 `keyWindowScreenFrame()` 永远同口径——两份实现早晚会漂。
    static func screenPoint(_ point: CGPoint, in window: UIWindow) -> CGPoint {
        let fixed = window.screen.fixedCoordinateSpace
        let fixedPoint = window.convert(point, to: fixed)
        let orientation = name(for: window) ?? "portrait"
        return screenRect(
            fromFixed: CGRect(origin: fixedPoint, size: .zero),
            fixedBounds: fixed.bounds,
            orientation: orientation
        ).origin
    }

    /// `screenPoint(_:in:)` 的逆：整屏逻辑坐标 → 这个 window 的坐标。
    ///
    /// SDK 的绘制层（触点标记 / 轨迹）一直按 **window 坐标**画，而 core 的 `drawTouchVisualizer`
    /// 发来的是注入用的**整屏**坐标（输入走设备面、不经 SDK 腿时才发）。App 不占满屏时——
    /// iPad 台前调度 / Split View、Duo 兼容窗口——两者差一个窗口原点，agent 触点会画偏。
    static func windowPoint(fromScreen point: CGPoint, in window: UIWindow) -> CGPoint {
        let fixed = window.screen.fixedCoordinateSpace
        let orientation = name(for: window) ?? "portrait"
        let fixedPoint = fixedPoint(fromScreen: point, fixedBounds: fixed.bounds, orientation: orientation)
        return window.convert(fixedPoint, from: fixed)
    }

    /// 优先从 key window 相对 fixedCoordinateSpace 的实际旋转取方向；scene 枚举仅作回退。
    static func currentName() -> String? {
        let windows = activeWindows()
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        if let window, let geometryName = name(for: window) { return geometryName }
        let scene = window?.windowScene ?? windows.compactMap(\.windowScene).first
        return scene.flatMap { name(rawValue: $0.interfaceOrientation.rawValue) }
    }
    #else
    static func currentName() -> String? { nil }
    #endif
}
