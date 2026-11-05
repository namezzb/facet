#if canImport(UIKit)
import UIKit
import ObjectiveC.runtime

/// Read-only model-layer and standard hit-test facts. No draw/hitTest invocation or pixel replay.
enum UIKitOcclusionCollector {
    static func known(_ value: Any?) -> [String: Any] { ["state": "known", "value": value ?? NSNull()] }
    static func unknown(_ reason: String) -> [String: Any] { ["state": "unknown", "reason": reason] }
    private static func json(_ values: [String: Any]) -> [String: JSONValue] { values.mapValues(JSONValue.init) }
    /// A rectangle only becomes a fact when every edge is a number JSON can carry.
    /// UIKit hands out empty, null and infinite rectangles, and a single one of
    /// those used to make the whole snapshot fail to encode.
    private static func rect(_ r: CGRect) -> [String: Double]? {
        let values = [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
        guard values.allSatisfy(\.isFinite) else { return nil }
        return ["x": values[0], "y": values[1], "w": values[2], "h": values[3]]
    }
    private static func sameMethod(_ view: UIView, _ selector: Selector, as base: AnyClass) -> Bool {
        class_getMethodImplementation(type(of: view), selector) == class_getMethodImplementation(base, selector)
    }
    private static func owningWindow(_ layer: CALayer) -> UIWindow? {
        var current: CALayer? = layer
        while let candidate = current {
            if let view = candidate.delegate as? UIView {
                if let window = view as? UIWindow { return window }
                if let window = view.window { return window }
            }
            current = candidate.superlayer
        }
        return nil
    }
    static func frameInScreen(_ layer: CALayer) -> CGRect? {
        guard let window = owningWindow(layer) else { return nil }
        return window.convert(layer.convert(layer.bounds, to: window.layer), to: window.screen.coordinateSpace)
    }
    private static func screenPoint(_ point: CGPoint, layer: CALayer) -> CGPoint {
        guard let window = owningWindow(layer) else { return layer.convert(point, to: nil) }
        return window.convert(layer.convert(point, to: window.layer), to: window.screen.coordinateSpace)
    }
    /// 图层局部坐标 → 屏幕的 2D 仿射 `[a, b, c, d, tx, ty]`（与 protocol `localToScreen` 同序）。
    ///
    /// 带旋转 / 缩放的图层也能原样报：protocol 侧按逆矩阵把屏幕点映回局部再判填充与裁剪，
    /// 旋转后的裁剪也不会被换成更大的外包框（`snapshot-paint.test.ts` 有用例）。早先这里只认纯平移，
    /// 快照 879d5fab 里一个带 transform 的 8×5 箭头因此整条报 unknown、自己进不了绘制判定（310 §17.43）。
    /// 只在三种情况下不报：
    /// - **透视**：三点差分推出的仿射在 bounds 远角对不上（CATransform3D 的 m34 等让映射不再是仿射）；
    /// - **奇异**：线性部分不可逆（缩放到 0），逆映射不存在；
    /// - **与 frame 不同口径**：bounds 四角映射后的外包框必须就是节点 `frame`（`frameInScreen` 的定义）。
    static func affineMapping(_ layer: CALayer, frame: CGRect) -> [Double]? {
        let b = layer.bounds
        let p = screenPoint(b.origin, layer: layer)
        let x = screenPoint(CGPoint(x: b.minX + 1, y: b.minY), layer: layer)
        let y = screenPoint(CGPoint(x: b.minX, y: b.minY + 1), layer: layer)
        let corners = [CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)]
            .map { screenPoint($0, layer: layer) }
        return affineMapping(origin: p, unitX: x, unitY: y, size: b.size, mappedCorners: [p] + corners, frame: frame)
    }

    /// `affineMapping(_:frame:)` 的纯计算部分（单测直接喂点）。`mappedCorners` 依次是
    /// bounds 的左上、右上、左下、右下四角映射到屏幕后的点。
    static func affineMapping(origin p: CGPoint, unitX x: CGPoint, unitY y: CGPoint, size: CGSize,
                              mappedCorners: [CGPoint], frame: CGRect) -> [Double]? {
        let m = [Double(x.x - p.x), Double(x.y - p.y), Double(y.x - p.x), Double(y.y - p.y), Double(p.x), Double(p.y)]
        guard m.allSatisfy(\.isFinite), mappedCorners.count == 4,
              mappedCorners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              abs(m[0] * m[3] - m[1] * m[2]) > 0.000001 else { return nil }
        let w = Double(size.width), h = Double(size.height)
        let local = [(0.0, 0.0), (w, 0.0), (0.0, h), (w, h)]
        for (point, (lx, ly)) in zip(mappedCorners, local) {
            let px = m[0] * lx + m[2] * ly + m[4], py = m[1] * lx + m[3] * ly + m[5]
            guard abs(Double(point.x) - px) < 0.01, abs(Double(point.y) - py) < 0.01 else { return nil }
        }
        let xs = mappedCorners.map { Double($0.x) }, ys = mappedCorners.map { Double($0.y) }
        guard abs(xs.min()! - Double(frame.minX)) < 0.01, abs(ys.min()! - Double(frame.minY)) < 0.01,
              abs(xs.max()! - Double(frame.maxX)) < 0.01, abs(ys.max()! - Double(frame.maxY)) < 0.01 else { return nil }
        return m
    }

    /// 触摸证据仍只认纯平移：它不带映射，服务端拿节点 `frame` 当命中区，而旋转后的命中区不是外包框。
    private static func translationMapping(_ layer: CALayer, frame: CGRect) -> [Double]? {
        guard let m = affineMapping(layer, frame: frame), abs(m[0] - 1) < 0.000001, abs(m[1]) < 0.000001,
              abs(m[2]) < 0.000001, abs(m[3] - 1) < 0.000001 else { return nil }
        return m
    }
    private static func animated(_ layer: CALayer) -> Bool {
        var current: CALayer? = layer
        while let value = current {
            if !(value.animationKeys() ?? []).isEmpty { return true }
            current = value.superlayer
        }
        return false
    }
    private static func color(_ value: CGColor) -> String? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(cgColor: value).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        var c = [a, r, g, b].map { Int(($0.clamped01 * 255).rounded()) }
        // A fractional CGColor alpha must never round up into an opaque proof.
        if a < 1 { c[0] = min(254, c[0]) }
        return String(format: "#%02X%02X%02X%02X", c[0], c[1], c[2], c[3])
    }
    static func paint(layer: CALayer, frame: CGRect, children: [DisplayItem]) -> [String: JSONValue] {
        let view = (layer.delegate as? UIView).flatMap { $0.layer === layer ? $0 : nil }
        let nativeChildren = layer.sublayers ?? []
        let ids = nativeChildren.map { child -> Int in
            let backing = (child.delegate as? UIView).flatMap { $0.layer === child ? $0 : nil }
            return objectOid(backing ?? child)
        }
        let emitted = children.map(\.oid)
        // 采集器会主动剪掉一部分 sublayer（屏外整页、视频/动画内部渲染层、Inspector 自己的
        // 浮层、深度超限）。拿「集合完全相等」当判据，等于让**我们自己的剪枝**把子序证明
        // 一起毁掉：优酷详情页的 `UILayoutContainerView` 只是隐藏了导航栏（整页移出屏外），
        // childOrder 就报 unknown，而它是全屏内容的共同祖先，于是整屏一点遮挡都判不出（320）。
        // 剩下那些孩子的前后关系仍然是**事实**，照报；被剪掉的那些另记一条只加墨的检查。
        var order: [String: Any] = unknown("layer-child-set-incomplete")
        var omittedPainters = false
        if Set(ids).count == ids.count, Set(emitted).count == emitted.count, Set(emitted).isSubset(of: Set(ids)),
           nativeChildren.allSatisfy({ $0.zPosition.isFinite }) {
            let ranked = nativeChildren.enumerated().sorted { a, b in a.element.zPosition == b.element.zPosition ? a.offset < b.offset : a.element.zPosition < b.element.zPosition }
            order = known(ranked.compactMap { emitted.firstIndex(of: ids[$0.offset]) })
            omittedPainters = ids.count != emitted.count
        }
        // 逐项报告，不用 else-if 链：一条读不到不该把别的检查也吞掉，消费侧要按「只加墨」
        // 还是「能减/能挪」分类（310 §17.42 A 的契约此前只落了 Android 一半）。
        var checks: [[String: Any]] = []
        func check(_ name: String, _ reason: String?, _ state: String = "unsupported") {
            checks.append(reason.map { ["name": name, "state": state, "reason": $0] } ?? ["name": name, "state": "passed"])
        }
        check("animation", animated(layer) ? "active-layer-animation" : nil)
        check("mask-or-filter", layer.mask != nil || layer.compositingFilter != nil
            || !(layer.filters ?? []).isEmpty || !(layer.backgroundFilters ?? []).isEmpty ? "mask-or-filter-unobserved" : nil)
        check("rasterization", layer.shouldRasterize || layer.allowsEdgeAntialiasing ? "rasterization-or-edge-antialiasing" : nil)
        check("subtree-corner-clip", layer.masksToBounds && layer.cornerRadius > 0 && !children.isEmpty ? "rounded-subtree-clip-unrepresented" : nil)
        if let view {
            let ordinary = sameMethod(view, #selector(UIView.draw(_:)), as: UIView.self)
                && sameMethod(view, NSSelectorFromString("drawLayer:inContext:"), as: UIView.self)
            // `drawRect:` 画进的是这个图层自己的 backing store，改不了别的图层已经合成好的
            // 像素，所以与 Android 覆写 `onDraw` 同名同 reason（protocol 的 onlyAddsInk）。
            check("content", !ordinary && type(of: view) != UILabel.self ? "custom-view-painter" : nil)
            check("material", view is UIVisualEffectView ? "material-compositing-unobserved" : nil)
        } else {
            // UIKit 26 places a transparent single-child layer between the root
            // shadow view and controller view. It is not another UIView identity.
            let owner = layer.delegate as? UIView
            let standardContainer = NSStringFromClass(type(of: layer)) == "_UIMultiLayer"
                && Bundle(for: type(of: layer)) == Bundle(for: UIView.self)
                && owner.map { NSStringFromClass(type(of: $0)) == "UIDropShadowView" } == true
                && layer.contents == nil && layer.backgroundColor == nil && layer.cornerRadius == 0
                && nativeChildren.count == 1 && CATransform3DIsIdentity(layer.sublayerTransform)
            let custom = type(of: layer) != CALayer.self && type(of: layer) != CAGradientLayer.self && !standardContainer
            check("layer-content", custom ? "custom-layer-painter" : nil)
        }
        // 连续圆角（squircle）与我们能表达的圆角矩形不是同一个形状，但它只有在**真的被画
        // 出来**或**真的用于裁剪**时才影响屏幕：既不绘制也不 masksToBounds 的图层上，圆角是
        // 惰性的。iOS 18 的 UIWindow 下就有这么一个全屏 UIDropShadowView，62pt 连续圆角、
        // clipBounds 为 null、background/foreground 都是空——它是所有 App 内容的共同祖先，
        // 原先会把整屏后代的 compositing 全变成 unknown，一个场景都判不出遮挡。
        let squircle = layer.cornerRadius > 0 && layer.cornerCurve != .circular
            && (layer.backgroundColor != nil || layer.contents != nil || layer.borderWidth > 0 || layer is CAGradientLayer || layer.masksToBounds)
        check("corner-curve", squircle ? "continuous-corner-unrepresented" : nil)
        check("child-set", omittedPainters ? "omitted-sublayer-painter" : nil)
        var fills: [[String: Any]] = []
        var background: [String: Any] = known(fills)
        let localBounds = rect(CGRect(origin: .zero, size: layer.bounds.size))
        let radius = Double(layer.cornerRadius)
        func fill(colors: [String], kind: String) -> [String: Any]? {
            guard let localBounds, radius.isFinite else { return nil }
            let corners: [CACornerMask] = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner, .layerMinXMaxYCorner]
            return ["frame": localBounds, "radii": corners.flatMap { layer.maskedCorners.contains($0) ? [radius, radius] : [0.0, 0.0] }, "kind": kind, "colors": colors, "alpha": 1.0]
        }
        if let bg = layer.backgroundColor {
            if let hex = color(bg), let solid = fill(colors: [hex], kind: "solid") { fills.append(solid) }
            else { background = unknown(color(bg) == nil ? "background-color-space" : "non-finite-layer-geometry") }
        }
        if let gradient = layer as? CAGradientLayer, let raw = gradient.colors {
            let colors = raw.compactMap { value -> String? in
                guard CFGetTypeID(value as CFTypeRef) == CGColor.typeID else { return nil }
                return color(value as! CGColor)
            }
            if colors.count == raw.count && (2...64).contains(colors.count) && gradient.type == .axial,
               let axial = fill(colors: colors, kind: "linear-gradient") {
                fills.append(axial)
            } else if colors.count == raw.count { check("layer-geometry", "non-finite-layer-geometry") }
            else { check("gradient", "gradient-unrepresented") }
        }
        if background["state"] as? String == "known" { background = known(fills) }
        let transform = affineMapping(layer, frame: frame)
        // 概括 reason 取第一条未通过的检查，与 Android 的 CompositingInspection 同口径。
        let gap = checks.first { $0["state"] as? String != "passed" }?["reason"] as? String
        return json(["collector": "uikit", "background": background, "foreground": known([]), "childOrder": order,
            "compositing": gap.map(unknown) ?? known("source-over"), "compositingChecks": checks,
            "localToScreen": transform.map(known) ?? unknown("non-affine-layer-mapping"),
            "clipBounds": layer.masksToBounds ? (localBounds.map(known) ?? unknown("non-finite-layer-geometry")) : known(nil),
            "childClipBounds": known(nil)])
    }

    static func touch(layer: CALayer, frame: CGRect, children: [DisplayItem]) -> [String: JSONValue] {
        func gap(_ reason: String) -> [String: JSONValue] { json(unknown(reason)) }
        guard let view = (layer.delegate as? UIView).flatMap({ $0.layer === layer ? $0 : nil }) else {
            return gap("layer-is-not-an-input-view")
        }
        let base: AnyClass = view is UIWindow ? UIWindow.self : UIView.self
        let standard = sameMethod(view, #selector(UIView.hitTest(_:with:)), as: base) && sameMethod(view, #selector(UIView.point(inside:with:)), as: base)
        // UIKit's resting root-controller containers gate a single full-bounds child.
        // The adapter never claims a self hit or supports custom/multi-child transitions.
        let name = NSStringFromClass(type(of: view))
        let frameworkGate = ["UITransitionView", "UIDropShadowView"].contains(name)
            && Bundle(for: type(of: view)) == Bundle(for: UIView.self)
            && view.subviews.count == 1 && view.subviews[0].frame == view.bounds
        guard standard || frameworkGate else { return gap("custom-hit-test-or-point-inside") }
        guard !animated(layer), translationMapping(layer, frame: frame) != nil else { return gap("touch-animation-or-transform-unobserved") }
        guard abs(view.alpha - 0.01) > 0.000001 else { return gap("touch-alpha-threshold") }
        return json(["state": "known", "collector": "uikit", "selfHit": !frameworkGate,
            "rejectsSubtree": !view.isUserInteractionEnabled || view.isHidden || view.alpha < 0.01,
            "childRuntimeIds": view.subviews.map { "@ios-\(objectOid($0))" }])
    }
    static func windowGroup(_ window: UIWindow) -> [String: JSONValue]? {
        let scene = window.windowScene.map { String(objectOid($0)) } ?? "legacy"
        let level = Double(window.windowLevel.rawValue)
        // A level that is not a number cannot order anything, and must never
        // reach the encoder: one of these fails the whole snapshot.
        guard level.isFinite else { return nil }
        return json(["collector": "uikit", "id": "\(objectOid(window.screen)):\(scene)", "level": level])
    }
}

private extension CGFloat { var clamped01: CGFloat { Swift.min(1, Swift.max(0, self)) } }
#endif
