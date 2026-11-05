import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(WebKit)
import WebKit
#endif

#if canImport(UIKit) && canImport(WebKit)

/// Kernel-independent WebView view-tree collector (see planning/172). On iOS there is effectively
/// one kernel — `WKWebView` (App Store rules + JIT lockdown mean UC/X5/Alipay all wrap WebKit) —
/// so a direct collector is used rather than the multi-kernel adapter layer needed on Android.
///
/// Contract fit (mirrors FlutterViewTreeCollector):
///  - prefetch(): discovers live WKWebViews from the active window scenes, runs the async DOM walk
///    on each via `evaluateJavaScript`, and caches the parsed subtree keyed by view identity.
///  - collectSubtree(container): returns the cached subtree for that container synchronously.
///
/// Phase A reported "tree" only; Phase B (planning/215) adds detail/hitTest/highlight.
final class WebViewTreeCollector: ViewTreeCollector {
    let source: String = "webview"

    /// Per-webview conversion context captured at prefetch time, needed by the
    /// on-demand ops (detail/hitTest/highlight) to translate CSS px <-> points.
    private struct WebViewContext {
        weak var webView: WKWebView?
        let k: Double
        let insetLeft: Double
        let insetTop: Double
        let scene: [String: Any]?
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var timedOut = false
    // Keyed by ObjectIdentifier(webView). Items are pre-converted to container-relative points.
    private var cache: [ObjectIdentifier: [DisplayItem]] = [:]
    // Keyed by webview slot index (== oid bits 16..23), assigned in discovery order.
    private var contexts: [Int: WebViewContext] = [:]

    func canCollect(view: UIView) -> Bool { view is WKWebView }

    func capabilities() -> [String] { ["tree", "detail", "hitTest", "highlight"] }

    func prefetch(completion: @escaping () -> Void) {
        lock.lock()
        timedOut = false
        cache.removeAll()
        contexts.removeAll()
        generation &+= 1
        let gen = generation
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { completion(); return }
            let webViews = Self.discoverWebViews()
            if webViews.isEmpty { completion(); return }
            var remaining = webViews.count
            func settle() {
                remaining -= 1
                if remaining == 0 { completion() }
            }
            for (index, wv) in webViews.enumerated() {
                // planning/335: DOM 变化信号（幂等）。wait 的第一帧必然走到这里，之后的变化由它唤醒。
                WebViewChangeSignal.install(on: wv)
                // WKWebView's scroll view pushes web content in by its adjusted content inset
                // (safe area / status bar under `.automatic` behavior). getBoundingClientRect is
                // relative to the *visual viewport*, whose origin sits at that inset inside the
                // WebView — so the inset must be added on top of the host-origin translate the
                // core stitch applies, or the whole subtree is shifted up (typically by the
                // safe-area top). Inset is in points, added after the CSS→points scale.
                let key = ObjectIdentifier(wv)
                // Multi-webview oid namespacing: each webview gets a 64k slot so DOM seq ids
                // from different webviews never collide (planning/215).
                let oidOffset = index << 16
                wv.evaluateJavaScript(Self.walkJS) { [weak self, weak wv] result, _ in
                    // completion handler is delivered on the main thread
                    guard let self, let wv else { settle(); return }
                    let scale = Double(wv.window?.screen.scale ?? UIScreen.main.scale)
                    let inset = wv.scrollView.adjustedContentInset
                    let insetLeft = Double(inset.left), insetTop = Double(inset.top)
                    let zoomScale = Double(wv.scrollView.zoomScale)
                    let items = Self.parseTree(result, scale: scale, insetLeft: insetLeft, insetTop: insetTop, oidOffset: oidOffset, zoomScale: zoomScale)
                    let dpr = ((result as? [String: Any])?["dpr"] as? Double)
                        ?? ((result as? [String: Any])?["dpr"] as? NSNumber)?.doubleValue ?? 1.0
                    let k = (scale > 0 ? dpr / scale : dpr) * zoomScale
                    self.lock.lock()
                    if gen == self.generation, let items {
                        self.cache[key] = items
                        self.contexts[index] = WebViewContext(webView: wv, k: k, insetLeft: insetLeft, insetTop: insetTop, scene: (result as? [String: Any])?["paintScene"] as? [String: Any])
                    }
                    self.lock.unlock()
                    settle()
                }
            }
        }
    }

    func collectSubtree(container: UIView) -> [DisplayItem] {
        lock.lock()
        defer { lock.unlock() }
        if timedOut { return [Self.timeoutHintItem()] }
        return cache[ObjectIdentifier(container)] ?? []
    }

    func domEvidence(container: UIView) -> [String: Any]? {
        lock.lock(); defer { lock.unlock() }
        let matches = contexts.filter { $0.value.webView === container }
        guard matches.count == 1, let (slot, context) = matches.first, var scene = context.scene,
              let webView = context.webView else { return nil }
        scene["semanticOidBase"] = Self.oidBase + (slot << 16)
        var valid = container.bounds.origin == .zero && !webView.scrollView.isZooming
        let document = (scene["documents"] as? [[String: Any]])?.first
        let viewport = document?["viewport"] as? [String: Any]
        if let width = viewport?["w"] as? Double {
            valid = valid && abs(width * context.k - (container.bounds.width - context.insetLeft - Double(webView.scrollView.adjustedContentInset.right))) < 1
        } else { valid = false }
        if let visual = document?["visualViewport"] as? [String: Any], let zoom = visual["scale"] as? Double,
           let scroll = document?["scroll"] as? [String: Any], let x = scroll["x"] as? Double, let y = scroll["y"] as? Double {
            let inset = webView.scrollView.adjustedContentInset
            valid = valid && abs(zoom - Double(webView.scrollView.zoomScale)) < 0.001
                && abs(Double(inset.left) - context.insetLeft) < 0.1 && abs(Double(inset.top) - context.insetTop) < 0.1
                && abs(x * context.k - Double(webView.scrollView.contentOffset.x + inset.left)) < 1
                && abs(y * context.k - Double(webView.scrollView.contentOffset.y + inset.top)) < 1
        } else { valid = false }
        var ancestor: UIView? = container
        while let view = ancestor {
            valid = valid && view.transform.isIdentity && CATransform3DIsIdentity(view.layer.sublayerTransform)
                && CATransform3DIsAffine(view.layer.transform) && (view.layer.animationKeys() ?? []).isEmpty
            ancestor = view.superview
        }
        if valid, let window = container.window {
            let origin = container.convert(CGPoint(x: context.insetLeft, y: context.insetTop), to: window.screen.coordinateSpace)
            scene["localToScreen"] = ["state": "known", "value": [context.k, 0, 0, context.k, Double(origin.x), Double(origin.y)]]
        } else { scene["localToScreen"] = ["state": "unknown", "reason": "dom-host-mapping-unvalidated"] }
        return ["state": "known", "value": scene]
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        cache.removeAll()
        contexts.removeAll()
        generation &+= 1
        lock.unlock()
    }

    // MARK: - On-demand ops (Phase B)

    private func context(forOid oid: Int) -> (ctx: WebViewContext, jsId: Int)? {
        let rel = oid - Self.oidBase
        guard rel > 0 else { return nil }
        let index = rel >> 16
        let jsId = rel & 0xFFFF
        lock.lock()
        let ctx = contexts[index]
        lock.unlock()
        guard let ctx, jsId > 0 else { return nil }
        return (ctx, jsId)
    }

    func detail(oid: Int, completion: @escaping ([String: Any]?) -> Void) {
        guard let (ctx, jsId) = context(forOid: oid) else { completion(nil); return }
        DispatchQueue.main.async {
            guard let wv = ctx.webView else { completion(nil); return }
            let origin = wv.convert(CGPoint.zero, to: nil)
            wv.evaluateJavaScript(Self.detailJS(jsId: jsId)) { result, _ in
                guard let raw = result as? [String: Any] else { completion(nil); return }
                let tag = (raw["tag"] as? String) ?? "node"
                var webviewDebug: [String: String] = ["tag": tag]
                if let v = raw["domId"] as? String, !v.isEmpty { webviewDebug["domId"] = v }
                if let v = raw["cls"] as? String, !v.isEmpty { webviewDebug["cssClass"] = v }
                if let v = raw["role"] as? String, !v.isEmpty { webviewDebug["role"] = v }
                if let v = raw["aria"] as? String, !v.isEmpty { webviewDebug["ariaLabel"] = v }
                if let v = raw["href"] as? String, !v.isEmpty { webviewDebug["href"] = v }
                if let v = raw["outerHTML"] as? String, !v.isEmpty { webviewDebug["outerHTML"] = v }
                func num(_ key: String) -> Double {
                    (raw[key] as? Double) ?? (raw[key] as? NSNumber)?.doubleValue ?? 0
                }
                let frame: [String: Any] = [
                    "x": num("x") * ctx.k + ctx.insetLeft + Double(origin.x),
                    "y": num("y") * ctx.k + ctx.insetTop + Double(origin.y),
                    "width": num("w") * ctx.k,
                    "height": num("h") * ctx.k,
                ]
                var detail: [String: Any] = [
                    "className": tag,
                    "frame": frame,
                    "webviewDebug": webviewDebug,
                ]
                if let text = raw["text"] as? String, !text.isEmpty { detail["text"] = text }
                if let color = raw["color"] as? String { detail["color"] = color }
                if let bg = raw["backgroundColor"] as? String { detail["backgroundColor"] = bg }
                if let fs = raw["fontSize"] as? String { detail["fontSize"] = fs }
                completion(detail)
            }
        }
    }

    func hitTest(x: Double, y: Double, completion: @escaping ([String: Any]?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { completion(nil); return }
            self.lock.lock()
            let snapshot = self.contexts
            self.lock.unlock()
            var match: (index: Int, ctx: WebViewContext, cssX: Double, cssY: Double)?
            for (index, ctx) in snapshot {
                guard let wv = ctx.webView, wv.window != nil else { continue }
                let local = wv.convert(CGPoint(x: x, y: y), from: nil)
                guard wv.bounds.contains(local), ctx.k > 0 else { continue }
                let cssX = (Double(local.x) - ctx.insetLeft) / ctx.k
                let cssY = (Double(local.y) - ctx.insetTop) / ctx.k
                match = (index, ctx, cssX, cssY)
                break
            }
            guard let match, let wv = match.ctx.webView else { completion(nil); return }
            wv.evaluateJavaScript(Self.hitTestJS(cssX: match.cssX, cssY: match.cssY)) { result, _ in
                guard let raw = result as? [String: Any],
                      let rawEntries = raw["entries"] as? [[String: Any]], !rawEntries.isEmpty else {
                    completion(nil)
                    return
                }
                let entries: [[String: Any]] = rawEntries.compactMap { entry in
                    let jsId = (entry["id"] as? Int) ?? (entry["id"] as? NSNumber)?.intValue ?? 0
                    guard jsId > 0 else { return nil }
                    var out: [String: Any] = [
                        "oid": Self.oidBase + (match.index << 16) + jsId,
                        "className": (entry["className"] as? String) ?? "node",
                    ]
                    if let text = entry["text"] as? String, !text.isEmpty { out["text"] = text }
                    return out
                }
                completion(entries.isEmpty ? nil : ["entries": entries])
            }
        }
    }

    func highlight(oid: Int, durationMs: Int, completion: @escaping (Bool) -> Void) {
        guard let (ctx, jsId) = context(forOid: oid) else { completion(false); return }
        DispatchQueue.main.async {
            guard let wv = ctx.webView else { completion(false); return }
            wv.evaluateJavaScript(Self.highlightJS(jsId: jsId, durationMs: durationMs)) { result, _ in
                completion((result as? Bool) ?? (result as? NSNumber)?.boolValue ?? false)
            }
        }
    }

    // MARK: - Discovery

    private static func discoverWebViews() -> [WKWebView] {
        var out: [WKWebView] = []
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows where !window.isHidden {
                collect(window, into: &out)
            }
        }
        return out
    }

    private static func collect(_ view: UIView, into out: inout [WKWebView]) {
        if let wk = view as? WKWebView {
            out.append(wk)
            return // a WKWebView's own subviews aren't walked for more webviews
        }
        for sub in view.subviews { collect(sub, into: &out) }
    }

    // MARK: - Parsing (bridged JS object -> DisplayItem, with coordinate conversion)

    /// The JS walk returns a plain object, which WKWebView bridges to `[String: Any]`. DOM rects
    /// are CSS px, viewport-relative. iOS stitching (offsetCollectedItems) only TRANSLATES by the
    /// host view's screen-point origin — no scaling — so we output points directly:
    /// `frame = cssRect * (devicePixelRatio / screenScale) * nativeZoomScale + inset`.
    /// DOM evidence independently validates the native/JS viewport and scroll alignment.
    static func parseTree(_ result: Any?, scale: Double, insetLeft: Double = 0, insetTop: Double = 0, oidOffset: Int = 0, zoomScale: Double = 1) -> [DisplayItem]? {
        guard let dict = result as? [String: Any] else { return nil }
        guard zoomScale.isFinite, zoomScale > 0 else { return nil }
        let dpr = (dict["dpr"] as? Double) ?? (dict["dpr"] as? NSNumber)?.doubleValue ?? 1.0
        guard let root = dict["root"] as? [String: Any] else { return [] }
        let k = (scale > 0 ? dpr / scale : dpr) * zoomScale
        return [withWalkDiagnostics(parseNode(root, k: k, insetLeft: insetLeft, insetTop: insetTop, oidOffset: oidOffset), result: dict)]
    }

    private static func d(_ v: Any?) -> Double {
        if let n = v as? Double { return n.isFinite ? n : 0 }
        if let n = v as? NSNumber { let x = n.doubleValue; return x.isFinite ? x : 0 }
        return 0
    }

    private static func str(_ v: Any?) -> String? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        return s
    }

    private static func optD(_ v: Any?) -> Double? {
        if let n = v as? Double { return n.isFinite ? n : nil }
        if let n = v as? NSNumber, !(n is NSNull) { let x = n.doubleValue; return x.isFinite ? x : nil }
        return nil
    }

    private static func optB(_ v: Any?) -> Bool? {
        if let value = v as? Bool { return value }
        if let value = v as? NSNumber, !(value is NSNull) { return value.boolValue }
        return nil
    }

    private static func withWalkDiagnostics(_ root: DisplayItem, result: [String: Any]) -> DisplayItem {
        var debug = root.webviewDebug ?? [:]
        let count = (result["count"] as? Int) ?? (result["count"] as? NSNumber)?.intValue ?? 0
        debug["captureNodeCount"] = String(count)
        debug["captureTruncated"] = String(optB(result["truncated"]) ?? false)
        if let ms = optD(result["ms"]) { debug["captureDurationMs"] = formatNumber(ms) }
        if let document = result["doc"] as? [String: Any] {
            let pairs = [("url", "documentUrl"), ("title", "documentTitle"), ("lang", "documentLang"), ("ready", "documentReadyState"), ("viewport", "viewport")]
            for (rawKey, debugKey) in pairs {
                if let value = str(document[rawKey]) { debug[debugKey] = value }
            }
        }
        return DisplayItem(
            cls: root.cls, oid: root.oid, frame: root.frame, bounds: root.bounds,
            alpha: root.alpha, isHidden: root.isHidden,
            accessibilityIdentifier: root.accessibilityIdentifier, accessibilityLabel: root.accessibilityLabel, text: root.text,
            representedAsKeyWindow: root.representedAsKeyWindow, windowLevel: root.windowLevel,
            click: root.click, longClick: root.longClick, enabled: root.enabled, selected: root.selected, focused: root.focused,
            scrollable: root.scrollable, scrollDirection: root.scrollDirection,
            backgroundColor: root.backgroundColor, cornerRadius: root.cornerRadius,
            textColor: root.textColor, textSize: root.textSize, textFont: root.textFont, textWeight: root.textWeight,
            textMaxLines: root.textMaxLines, textAlignment: root.textAlignment,
            lineHeight: root.lineHeight, lineSpacing: root.lineSpacing, lineCount: root.lineCount, truncated: root.truncated,
            textInnerBoundsX: root.textInnerBoundsX, textInnerBoundsY: root.textInnerBoundsY,
            textInnerBoundsW: root.textInnerBoundsW, textInnerBoundsH: root.textInnerBoundsH,
            clipsToBounds: root.clipsToBounds,
            scrollOffsetX: root.scrollOffsetX, scrollOffsetY: root.scrollOffsetY,
            contentWidth: root.contentWidth, contentHeight: root.contentHeight,
            contentInsetTop: root.contentInsetTop, contentInsetLeft: root.contentInsetLeft,
            contentInsetBottom: root.contentInsetBottom, contentInsetRight: root.contentInsetRight,
            safeAreaTop: root.safeAreaTop, safeAreaLeft: root.safeAreaLeft, safeAreaBottom: root.safeAreaBottom, safeAreaRight: root.safeAreaRight,
            elevation: root.elevation, rotation: root.rotation, scaleX: root.scaleX, scaleY: root.scaleY,
            borderWidth: root.borderWidth, borderColor: root.borderColor,
            classChain: root.classChain, memoryAddress: root.memoryAddress, hostViewController: root.hostViewController,
            source: root.source, virtual: root.virtual, flutterDebug: root.flutterDebug, webviewDebug: debug,
            associatedData: root.associatedData, associatedDataScope: root.associatedDataScope,
            subitems: root.subitems, displayName: root.displayName,
            focusable: root.focusable, editable: root.editable, editing: root.editing, placeholder: root.placeholder, value: root.value, visibilityScope: root.visibilityScope
        )
    }

    private static func formatNumber(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
    }

    /// DOM/CSS-only evidence. Values are bounded strings so the public ViewNode schema stays unchanged.
    private static let webviewDebugFields: [(String, String)] = [
        ("geometrySource", "geometrySource"), ("tid", "testId"), ("path", "domPath"), ("ir", "interactiveReasons"),
        ("ad", "ariaDescription"), ("aD", "ariaDisabled"), ("ae", "ariaExpanded"),
        ("ac", "ariaChecked"), ("aS", "ariaSelected"), ("nm", "name"),
        ("target", "target"), ("auto", "autocomplete"), ("im", "inputMode"),
        ("ce", "contentEditable"), ("val", "value"), ("vs", "valueState"),
        ("disp", "display"), ("pos", "position"), ("ov", "overflow"),
        ("pe", "pointerEvents"), ("box", "boxModel"), ("rads", "borderRadii"),
        ("sh", "boxShadow"), ("ol", "outline"), ("fil", "filter"),
        ("bfil", "backdropFilter"), ("tor", "transformOrigin"), ("ws", "whiteSpace"),
        ("ls", "letterSpacing"), ("td", "textDecoration"), ("to", "textOverflow"),
        ("ofit", "objectFit"), ("opos", "objectPosition"), ("alt", "alt"),
        ("pb", "pseudoBefore"), ("pa", "pseudoAfter"), ("stack", "stackingContext"),
        ("shadow", "openShadowRoot"), ("fsrc", "frameSrc"), ("faccess", "frameAccess"),
    ]

    private static func parseNode(_ node: [String: Any], k: Double, insetLeft: Double, insetTop: Double, oidOffset: Int) -> DisplayItem {
        let id = (node["id"] as? Int) ?? (node["id"] as? NSNumber)?.intValue ?? 0
        let tag = (node["tag"] as? String) ?? "node"
        let x = d(node["x"]) * k + insetLeft
        let y = d(node["y"]) * k + insetTop
        let w = d(node["w"]) * k
        let h = d(node["h"]) * k

        let children: [DisplayItem]
        if let kids = node["children"] as? [[String: Any]] {
            children = kids.map { parseNode($0, k: k, insetLeft: insetLeft, insetTop: insetTop, oidOffset: oidOffset) }
        } else {
            children = []
        }

        let cssCls = str(node["cls"])
        let intFrom: (Any?) -> Int? = { v in (v as? Int) ?? (v as? NSNumber)?.intValue }
        var webviewDebug: [String: String] = ["tag": tag]
        if let v = str(node["domId"]) { webviewDebug["domId"] = v }
        if let v = cssCls { webviewDebug["cssClass"] = v }
        if let v = str(node["role"]) { webviewDebug["role"] = v }
        if let v = str(node["aria"]) { webviewDebug["ariaLabel"] = v }
        if let v = str(node["href"]) { webviewDebug["href"] = v }
        if let v = str(node["itype"]) { webviewDebug["inputType"] = v }
        if let v = str(node["src"]) { webviewDebug["src"] = v }
        if let v = str(node["isz"]) { webviewDebug["imgSize"] = v }
        if let v = str(node["zi"]) { webviewDebug["zIndex"] = v }
        if let v = str(node["bgi"]) { webviewDebug["bgImage"] = v }
        if let v = str(node["ph"]) { webviewDebug["placeholder"] = v }
        for (rawKey, debugKey) in webviewDebugFields {
            if let value = str(node[rawKey]) { webviewDebug[debugKey] = value }
        }
        return domItem(
            cls: tag,
            oid: Self.oidBase + oidOffset + id,
            frame: RectPayload(x: x, y: y, width: w, height: h),
            bounds: RectPayload(x: 0, y: 0, width: w, height: h),
            accessibilityIdentifier: str(node["domId"]),
            accessibilityLabel: str(node["aria"]),
            text: str(node["text"]),
            click: (node["clickable"] as? Bool) ?? false,
            longClick: optB(node["lclick"]) ?? false,
            enabled: (node["en"] as? Bool) ?? true,
            selected: (node["sel"] as? Bool) ?? false,
            focused: node["foc"] as? Bool,
            focusable: node["focusable"] as? Bool,
            editable: node["editable"] as? Bool,
            scrollable: (node["scrollable"] as? Bool) ?? false,
            scrollDirection: str(node["sd"]),
            alpha: optD(node["op"]) ?? 1,
            hiddenSelf: ["hidden", "collapse"].contains(str(node["visibility"]) ?? ""),
            backgroundColor: str(node["bg"]),
            cornerRadius: optD(node["rad"]),
            borderWidth: optD(node["bw"]),
            borderColor: str(node["bc"]),
            textColor: str(node["col"]),
            textSize: optD(node["fs"]),
            textFont: str(node["ff"]),
            textWeight: intFrom(node["fw"]),
            textAlignment: str(node["ta"]),
            lineHeight: optD(node["lh"]),
            textMaxLines: intFrom(node["ml"]),
            lineSpacing: optD(node["lsp"]),
            lineCount: intFrom(node["lc"]),
            truncated: optB(node["tr"]),
            textInnerBoundsX: optD(node["tx"]).map { $0 * k },
            textInnerBoundsY: optD(node["ty"]).map { $0 * k },
            textInnerBoundsW: optD(node["tw"]).map { $0 * k },
            textInnerBoundsH: optD(node["th"]).map { $0 * k },
            clipsToBounds: node["clip"] as? Bool,
            rotation: optD(node["rot"]),
            scaleX: optD(node["kx"]),
            scaleY: optD(node["ky"]),
            scrollOffsetX: optD(node["sx"]).map { $0 * k },
            scrollOffsetY: optD(node["sy"]).map { $0 * k },
            contentWidth: optD(node["cw"]).map { $0 * k },
            contentHeight: optD(node["ch"]).map { $0 * k },
            classChain: cssCls?.split(separator: " ").map(String.init).filter { !$0.isEmpty },
            webviewDebug: webviewDebug,
            subitems: children
        )
    }

    /// Factory that fills the many optional DisplayItem fields with nil, keeping call sites terse.
    private static func domItem(
        cls: String, oid: Int, frame: RectPayload, bounds: RectPayload,
        accessibilityIdentifier: String?, accessibilityLabel: String?, text: String?,
        click: Bool, longClick: Bool = false, enabled: Bool = true, selected: Bool = false, focused: Bool? = nil,
        focusable: Bool? = nil, editable: Bool? = nil,
        scrollable: Bool, scrollDirection: String?,
        alpha: Double = 1, hiddenSelf: Bool = false,
        backgroundColor: String? = nil, cornerRadius: Double? = nil,
        borderWidth: Double? = nil, borderColor: String? = nil,
        textColor: String? = nil, textSize: Double? = nil, textFont: String? = nil, textWeight: Int? = nil,
        textAlignment: String? = nil, lineHeight: Double? = nil,
        textMaxLines: Int? = nil, lineSpacing: Double? = nil, lineCount: Int? = nil, truncated: Bool? = nil,
        textInnerBoundsX: Double? = nil, textInnerBoundsY: Double? = nil,
        textInnerBoundsW: Double? = nil, textInnerBoundsH: Double? = nil,
        clipsToBounds: Bool? = nil,
        rotation: Double? = nil, scaleX: Double? = nil, scaleY: Double? = nil,
        scrollOffsetX: Double? = nil, scrollOffsetY: Double? = nil,
        contentWidth: Double? = nil, contentHeight: Double? = nil,
        classChain: [String]?, webviewDebug: [String: String]? = nil, subitems: [DisplayItem]
    ) -> DisplayItem {
        DisplayItem(
            cls: cls, oid: oid, frame: frame, bounds: bounds,
            alpha: alpha, isHidden: hiddenSelf,
            accessibilityIdentifier: accessibilityIdentifier,
            accessibilityLabel: accessibilityLabel, text: text,
            representedAsKeyWindow: nil, windowLevel: nil,
            click: click, longClick: longClick, enabled: enabled, selected: selected, focused: focused,
            scrollable: scrollable, scrollDirection: scrollDirection,
            backgroundColor: backgroundColor, cornerRadius: cornerRadius,
            textColor: textColor, textSize: textSize, textFont: textFont, textWeight: textWeight,
            textMaxLines: textMaxLines, textAlignment: textAlignment,
            lineHeight: lineHeight, lineSpacing: lineSpacing, lineCount: lineCount, truncated: truncated,
            textInnerBoundsX: textInnerBoundsX, textInnerBoundsY: textInnerBoundsY,
            textInnerBoundsW: textInnerBoundsW, textInnerBoundsH: textInnerBoundsH,
            clipsToBounds: clipsToBounds,
            scrollOffsetX: scrollOffsetX, scrollOffsetY: scrollOffsetY,
            contentWidth: contentWidth, contentHeight: contentHeight,
            contentInsetTop: nil, contentInsetLeft: nil,
            contentInsetBottom: nil, contentInsetRight: nil,
            safeAreaTop: nil, safeAreaLeft: nil, safeAreaBottom: nil, safeAreaRight: nil,
            elevation: nil, rotation: rotation, scaleX: scaleX, scaleY: scaleY,
            borderWidth: borderWidth, borderColor: borderColor,
            classChain: classChain, memoryAddress: nil, hostViewController: nil,
            source: "webview", virtual: true, flutterDebug: nil,
            webviewDebug: webviewDebug,
            associatedData: nil,
            subitems: subitems,
            focusable: focusable, editable: editable, visibilityScope: "self"
        )
    }

    private static func timeoutHintItem() -> DisplayItem {
        domItem(
            cls: "WebView", oid: oidBase,
            frame: RectPayload(x: 0, y: 0, width: 0, height: 0),
            bounds: RectPayload(x: 0, y: 0, width: 0, height: 0),
            accessibilityIdentifier: nil, accessibilityLabel: nil,
            text: "[WebView] DOM collection timed out. Retry or check JS is enabled.",
            click: false, scrollable: false, scrollDirection: nil,
            classChain: nil, subitems: []
        )
    }

    /// Reserved high oid range for virtual DOM nodes; disambiguation is by `source` at routing.
    private static let oidBase = 0x7A00_0000

    /// Kernel-independent DOM walker. Returns a plain object, which WKWebView bridges to
    /// `[String: Any]`. Web-standard APIs only. Bounded (MAX_NODES/DEPTH) since it runs on the UI
    /// thread. Rects are CSS px, viewport-relative; `dpr` lets native convert to points.
    /// NOTE: kept byte-for-byte in sync with the Android copy in WebViewTreeParser.kt (planning/172).
    static let walkJS: String = FacetDomScripts.walk

    /// Resolves a node from the per-walk registry and returns its live attributes + computed
    /// style + truncated outerHTML. Rects are CSS px (native converts with the cached k/inset).
    static func detailJS(jsId: Int) -> String { """
(function(){
  var CW = window.__cw || {};
  var el = CW.reg ? CW.reg[\(jsId)] : null;
  if(!el || !el.getBoundingClientRect){ return null; }
  var r = CW.frameOf ? CW.frameOf(el) : null; if(!r)return null;
  var cs = null;
  try { cs = el.ownerDocument.defaultView.getComputedStyle(el); } catch(e){}
  var t='';
  for(var n=el.firstChild;n;n=n.nextSibling){ if(n.nodeType===3){ t+=n.nodeValue; } }
  t=t.replace(/\\s+/g,' ').replace(/^ | $/g,'');
  if(t.length>200){ t=t.slice(0,200)+'…'; }
  var html = el.outerHTML || '';
  if(html.length>800){ html = html.slice(0,800)+'…'; }
  var cls = null;
  if(el.className){ cls = (el.className.baseVal!==undefined) ? el.className.baseVal : (typeof el.className==='string' ? el.className : null); }
  return {
    tag: el.tagName ? el.tagName.toLowerCase() : 'node',
    domId: el.id || null,
    cls: cls,
    role: el.getAttribute ? el.getAttribute('role') : null,
    aria: el.getAttribute ? (el.getAttribute('aria-label') || el.getAttribute('title')) : null,
    href: el.getAttribute ? el.getAttribute('href') : null,
    text: t || null,
    x: r.left, y: r.top, w: r.width, h: r.height,
    color: cs ? cs.color : null,
    backgroundColor: cs ? cs.backgroundColor : null,
    fontSize: cs ? cs.fontSize : null,
    outerHTML: html || null
  };
})();
""" }

    /// elementFromPoint at CSS-px coordinates, then walks up the ancestor chain emitting every
    /// element known to the current walk registry (innermost first).
    static func hitTestJS(cssX: Double, cssY: Double) -> String {
        FacetDomScripts.hitTest.replacingOccurrences(of: "__FACET_X__", with: String(cssX))
            .replacingOccurrences(of: "__FACET_Y__", with: String(cssY))
    }

    /// Draws a fixed-position overlay over the node's current rect for the given duration.
    static func highlightJS(jsId: Int, durationMs: Int) -> String { """
(function(){
  var CW = window.__cw || {};
  var el = CW.reg ? CW.reg[\(jsId)] : null;
  if(!el || !el.getBoundingClientRect){ return false; }
  var r = CW.frameOf ? CW.frameOf(el) : null; if(!r)return null;
  var ov = document.createElement('div');ov.setAttribute('data-facet-highlight','true');
  ov.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;box-sizing:border-box;'
    + 'border:2px solid #ff3b30;background:rgba(255,59,48,.18);'
    + 'left:' + r.left + 'px;top:' + r.top + 'px;width:' + r.width + 'px;height:' + r.height + 'px;';
  document.documentElement.appendChild(ov);
  setTimeout(function(){ if(ov.parentNode){ ov.parentNode.removeChild(ov); } }, \(max(50, min(5000, durationMs))));
  return true;
})();
""" }
}

#endif
