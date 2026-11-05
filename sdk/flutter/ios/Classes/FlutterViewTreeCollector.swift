import Flutter
import UIKit
import FacetSDK

class FlutterViewTreeCollector: ViewTreeCollector {
    // Match ElementCollector: retained focus/render owners exceed 30 levels.
    private static let maxTreeDepth = 64

    let source: String = "flutter"
    let collectorID = "flutter-\(UUID().uuidString)"
    private let ids = CollectorNodeIds()
    private let hostView: () -> UIView?
    private weak var host: UIView?
    private var epoch: String?
    private var viewId: Int?
    private var cachedScene: [String: Any]?
    private let channel: FlutterMethodChannel
    private var cachedItems: [DisplayItem] = []
    private var timedOut = false
    private var generation: UInt64 = 0
    private let lock = NSLock()

    init(channel: FlutterMethodChannel, hostView: @escaping () -> UIView?) {
        self.channel = channel
        self.hostView = hostView
    }

    func canCollect(view: UIView) -> Bool {
        view === hostView()
    }
    func ownsNode(oid: Int) -> Bool { ids.local(oid) != nil }

    func capabilities() -> [String] {
        ["tree", "detail", "screenshot", "hitTest", "highlight"]
    }

    func detail(oid: Int, completion: @escaping ([String: Any]?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let (local, epoch) = self.ids.resolve(oid) else { completion(nil); return }
            self.channel.invokeMethod("detail", arguments: ["oid": local, "epoch": epoch]) { result in
                guard var detail = result as? [String: Any], self.ids.resolve(oid)?.epoch == epoch,
                      let host = self.host, self.canCollect(view: host), let window = host.window,
                      let frame = detail["frame"] as? [String: Any],
                      let x = frame["x"] as? Double, let y = frame["y"] as? Double,
                      let w = frame["width"] as? Double, let h = frame["height"] as? Double else { completion(nil); return }
                let rect = host.convert(CGRect(x: x, y: y, width: w, height: h), to: window.screen.coordinateSpace)
                guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy({ $0.isFinite }) else { completion(nil); return }
                detail["frame"] = ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
                completion(detail)
            }
        }
    }

    func screenshot(oid: Int, completion: @escaping (String?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let (local, epoch) = self.ids.resolve(oid) else { completion(nil); return }
            self.channel.invokeMethod("screenshot", arguments: ["oid": local, "epoch": epoch, "maxPixelRatio": 2.0]) { result in
                completion(result as? String)
            }
        }
    }

    func hitTest(x: Double, y: Double, completion: @escaping ([String: Any]?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let host = self.host, self.canCollect(view: host), let window = host.window,
                  let epoch = self.epoch, let viewId = self.viewId else { completion(nil); return }
            let point = host.convert(CGPoint(x: x, y: y), from: window.screen.coordinateSpace)
            self.channel.invokeMethod("hitTest", arguments: ["x": point.x, "y": point.y, "viewId": viewId, "epoch": epoch]) { result in
                guard var value = result as? [String: Any], value["epoch"] as? String == self.epoch, self.epoch == epoch else { completion(nil); return }
                for key in ["entries", "path"] {
                    if let entries = value[key] as? [[String: Any]] {
                        value[key] = entries.map { entry -> [String: Any] in
                            var mapped = entry
                            if let local = entry["oid"] as? Int { mapped["oid"] = self.ids.global(local, expectedEpoch: epoch) }
                            return mapped
                        }.filter { key != "entries" || $0["oid"] != nil }
                    }
                }
                completion(value)
            }
        }
    }

    func highlight(oid: Int, durationMs: Int, completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let (local, epoch) = self.ids.resolve(oid) else { completion(false); return }
            self.channel.invokeMethod("highlight", arguments: ["oid": local, "epoch": epoch, "durationMs": durationMs]) { result in
                completion((result as? Bool) ?? false)
            }
        }
    }

    func prefetch(completion: @escaping () -> Void) {
        lock.lock()
        timedOut = false
        cachedItems = []; cachedScene = nil; viewId = nil; epoch = nil
        generation &+= 1
        let currentGen = generation
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { completion(); return }
            self.channel.invokeMethod("collectTree", arguments: nil) { [weak self] result in
                guard let self else { completion(); return }
                self.lock.lock()
                if currentGen == self.generation {
                    if let envelope = result as? [String: Any], let epoch = envelope["epoch"] as? String,
                       let implicit = envelope["implicitViewId"] as? Int, let views = envelope["views"] as? [[String: Any]] {
                        let matches = views.filter { $0["viewId"] as? Int == implicit }
                        if matches.count == 1, let items = matches[0]["items"] as? [[String: Any]] {
                            self.ids.beginEpoch(epoch)
                            var locals = Set<Int>()
                            func collectIds(_ items: [[String: Any]]) {
                                for item in items { if let id = item["oid"] as? Int { locals.insert(id) }; collectIds(item["subitems"] as? [[String: Any]] ?? []) }
                            }
                            collectIds(items); self.ids.retain(locals)
                            func remap(_ item: [String: Any]) -> [String: Any] {
                                var value = item
                                if let local = item["oid"] as? Int { value["oid"] = self.ids.global(local) }
                                value["subitems"] = (item["subitems"] as? [[String: Any]] ?? []).map(remap)
                                return value
                            }
                            self.cachedItems = Self.parseDisplayItems(items.map(remap))
                            if var scene = matches[0]["renderScene"] as? [String: Any], let nodes = scene["nodes"] as? [[String: Any]] {
                                scene["nodes"] = nodes.map { node -> [String: Any] in
                                    var value = node
                                    value["ownerRuntimeIds"] = (node["ownerOids"] as? [Int] ?? []).compactMap { self.ids.global($0) }.map { "@ios-flutter-\($0)" }
                                    value.removeValue(forKey: "ownerOids")
                                    return value
                                }
                                self.cachedScene = scene
                            }
                            self.viewId = implicit; self.epoch = epoch
                        }
                    }
                }
                self.lock.unlock()
                completion()
            }
        }
    }

    func collectSubtree(container: UIView) -> [DisplayItem] {
        lock.lock()
        defer { lock.unlock() }
        guard canCollect(view: container) else { return [] }
        host = container
        if timedOut {
            return [Self.timeoutHintItem()]
        }
        if cachedItems.isEmpty { return [] }
        return Self.sanitizeItems(cachedItems)
    }

    func renderEvidence(container: UIView) -> [String: Any]? {
        lock.lock(); defer { lock.unlock() }
        guard var scene = cachedScene else { return nil }
        var valid = canCollect(view: container) && container.bounds.origin == .zero
        if let viewport = scene["viewport"] as? [String: Any], let w = viewport["w"] as? Double, let h = viewport["h"] as? Double {
            valid = valid && abs(w - container.bounds.width) < 0.1 && abs(h - container.bounds.height) < 0.1
        } else { valid = false }
        var ancestor: UIView? = container
        while let view = ancestor {
            let t = view.transform
            let sublayer = CATransform3DGetAffineTransform(view.layer.sublayerTransform)
            valid = valid && abs(t.a - 1) < 0.000001 && abs(t.d - 1) < 0.000001 && abs(t.b) < 0.000001 && abs(t.c) < 0.000001
                && CATransform3DIsAffine(view.layer.transform) && CATransform3DIsAffine(view.layer.sublayerTransform)
                && abs(sublayer.a - 1) < 0.000001 && abs(sublayer.d - 1) < 0.000001 && abs(sublayer.b) < 0.000001 && abs(sublayer.c) < 0.000001
                && (view.layer.animationKeys() ?? []).isEmpty
            ancestor = view.superview
        }
        if valid, let window = container.window {
            let point = container.convert(CGPoint.zero, to: window.screen.coordinateSpace)
            scene["localToScreen"] = ["state": "known", "value": [1.0, 0.0, 0.0, 1.0, Double(point.x), Double(point.y)]]
        } else { scene["localToScreen"] = ["state": "unknown", "reason": "flutter-host-mapping-unvalidated"] }
        return ["state": "known", "value": scene]
    }

    func dispose() {
        lock.lock(); defer { lock.unlock() }
        generation &+= 1; cachedItems = []; cachedScene = nil; viewId = nil; epoch = nil; host = nil; ids.clear()
    }

    private static func sanitizeItems(_ items: [DisplayItem], depth: Int = 0) -> [DisplayItem] {
        guard depth <= maxTreeDepth else { return [] }

        return items.compactMap { (item: DisplayItem) -> DisplayItem? in
            let f = item.frame
            guard f.x.isFinite, f.y.isFinite, f.width.isFinite, f.height.isFinite else {
                return nil
            }
            let sanitizedSubs: [DisplayItem] = depth == maxTreeDepth
                ? []
                : sanitizeItems(item.subitems, depth: depth + 1)
            guard sanitizedSubs.count == item.subitems.count else {
                return DisplayItem(
                    cls: item.cls, oid: item.oid, frame: item.frame, bounds: item.bounds,
                    alpha: item.alpha, isHidden: item.isHidden,
                    accessibilityIdentifier: item.accessibilityIdentifier,
                    accessibilityLabel: item.accessibilityLabel, text: item.text,
                    representedAsKeyWindow: nil, windowLevel: nil,
                    click: item.click, longClick: item.longClick, enabled: item.enabled,
                    selected: item.selected, focused: item.focused,
                    scrollable: item.scrollable, scrollDirection: item.scrollDirection,
                    backgroundColor: item.backgroundColor, cornerRadius: item.cornerRadius,
                    textColor: item.textColor, textSize: item.textSize,
                    textFont: item.textFont, textWeight: item.textWeight,
                    textMaxLines: item.textMaxLines, textAlignment: item.textAlignment,
                    lineHeight: item.lineHeight, lineSpacing: item.lineSpacing,
                    lineCount: item.lineCount, truncated: item.truncated,
                    textInnerBoundsX: item.textInnerBoundsX, textInnerBoundsY: item.textInnerBoundsY,
                    textInnerBoundsW: item.textInnerBoundsW, textInnerBoundsH: item.textInnerBoundsH,
                    clipsToBounds: item.clipsToBounds,
                    scrollOffsetX: item.scrollOffsetX, scrollOffsetY: item.scrollOffsetY,
                    contentWidth: item.contentWidth, contentHeight: item.contentHeight,
                    contentInsetTop: item.contentInsetTop, contentInsetLeft: item.contentInsetLeft,
                    contentInsetBottom: item.contentInsetBottom, contentInsetRight: item.contentInsetRight,
                    safeAreaTop: nil, safeAreaLeft: nil, safeAreaBottom: nil, safeAreaRight: nil,
                    elevation: item.elevation, rotation: item.rotation,
                    scaleX: item.scaleX, scaleY: item.scaleY,
                    borderWidth: item.borderWidth, borderColor: item.borderColor,
                    classChain: item.classChain, memoryAddress: nil, hostViewController: nil,
                    source: item.source, virtual: item.virtual, flutterDebug: item.flutterDebug,
                    associatedData: nil,
                    subitems: sanitizedSubs,
                    focusable: item.focusable, editable: item.editable, editing: item.editing, placeholder: item.placeholder, value: item.value
                )
            }
            return item
        }
    }

    func markTimedOut() {
        lock.lock()
        defer { lock.unlock() }
        timedOut = true
        cachedItems = []; cachedScene = nil; viewId = nil; epoch = nil
        generation &+= 1
    }

    // MARK: - JSON Parsing

    private static func parseDisplayItems(_ result: [[String: Any]]) -> [DisplayItem] {
        return result.compactMap { parseDisplayItem($0) }
    }

    private static func safeDouble(_ value: Any?, fallback: Double = 0) -> Double {
        guard let d = value as? Double, d.isFinite else { return fallback }
        return d
    }

    private static func safeOptDouble(_ value: Any?) -> Double? {
        guard let d = value as? Double, d.isFinite else { return nil }
        return d
    }

    private static func parseDisplayItem(_ json: [String: Any], depth: Int = 0) -> DisplayItem? {
        guard depth <= maxTreeDepth else { return nil }

        guard let cls = json["cls"] as? String,
              let oid = json["oid"] as? Int,
              let frameDict = json["frame"] as? [String: Any],
              let boundsDict = json["bounds"] as? [String: Any] else {
            return nil
        }

        let frame = parseRect(frameDict)
        let bounds = parseRect(boundsDict)

        let subitems: [DisplayItem]
        if let subitemsList = json["subitems"] as? [[String: Any]] {
            subitems = depth == maxTreeDepth
                ? []
                : subitemsList.compactMap { parseDisplayItem($0, depth: depth + 1) }
        } else {
            subitems = []
        }

        return DisplayItem(
            cls: cls,
            oid: oid,
            frame: frame,
            bounds: bounds,
            alpha: safeDouble(json["alpha"], fallback: 1.0),
            isHidden: (json["isHidden"] as? Bool) ?? false,
            accessibilityIdentifier: json["accessibilityIdentifier"] as? String,
            accessibilityLabel: json["accessibilityLabel"] as? String,
            text: json["text"] as? String,
            representedAsKeyWindow: nil,
            windowLevel: nil,
            click: json["click"] as? Bool,
            longClick: json["longClick"] as? Bool,
            enabled: json["enabled"] as? Bool,
            selected: json["selected"] as? Bool,
            focused: json["focused"] as? Bool,
            scrollable: json["scrollable"] as? Bool,
            scrollDirection: json["scrollDirection"] as? String,
            backgroundColor: json["backgroundColor"] as? String,
            cornerRadius: safeOptDouble(json["cornerRadius"]),
            textColor: json["textColor"] as? String,
            textSize: safeOptDouble(json["textSize"]),
            textFont: json["textFont"] as? String,
            textWeight: json["textWeight"] as? Int,
            textMaxLines: json["textMaxLines"] as? Int,
            textAlignment: json["textAlignment"] as? String,
            lineHeight: safeOptDouble(json["lineHeight"]),
            lineSpacing: safeOptDouble(json["lineSpacing"]),
            lineCount: json["lineCount"] as? Int,
            truncated: json["truncated"] as? Bool,
            textInnerBoundsX: safeOptDouble(json["textInnerBoundsX"]),
            textInnerBoundsY: safeOptDouble(json["textInnerBoundsY"]),
            textInnerBoundsW: safeOptDouble(json["textInnerBoundsW"]),
            textInnerBoundsH: safeOptDouble(json["textInnerBoundsH"]),
            clipsToBounds: json["clipsToBounds"] as? Bool,
            scrollOffsetX: safeOptDouble(json["scrollOffsetX"]),
            scrollOffsetY: safeOptDouble(json["scrollOffsetY"]),
            contentWidth: safeOptDouble(json["contentWidth"]),
            contentHeight: safeOptDouble(json["contentHeight"]),
            contentInsetTop: safeOptDouble(json["contentInsetTop"]),
            contentInsetLeft: safeOptDouble(json["contentInsetLeft"]),
            contentInsetBottom: safeOptDouble(json["contentInsetBottom"]),
            contentInsetRight: safeOptDouble(json["contentInsetRight"]),
            safeAreaTop: nil,
            safeAreaLeft: nil,
            safeAreaBottom: nil,
            safeAreaRight: nil,
            elevation: safeOptDouble(json["elevation"]),
            rotation: safeOptDouble(json["rotation"]),
            scaleX: safeOptDouble(json["scaleX"]),
            scaleY: safeOptDouble(json["scaleY"]),
            borderWidth: safeOptDouble(json["borderWidth"]),
            borderColor: json["borderColor"] as? String,
            classChain: json["classChain"] as? [String],
            memoryAddress: nil,
            hostViewController: nil,
            source: json["source"] as? String,
            virtual: json["virtual"] as? Bool,
            flutterDebug: Self.parseFlutterDebug(json["flutterDebug"], topLevelJson: json),
            associatedData: nil,
            subitems: subitems,
            focusable: json["focusable"] as? Bool, editable: json["editable"] as? Bool,
            placeholder: json["placeholder"] as? String, value: json["value"] as? String
        )
    }

    private static func parseFlutterDebug(_ value: Any?, topLevelJson: [String: Any]? = nil) -> FlutterDebugInfo? {
        guard let dict = value as? [String: Any] else { return nil }
        var creationLoc: CreationLocation?
        if let locDict = topLevelJson?["creationLocation"] as? [String: Any],
           let file = locDict["file"] as? String,
           let line = locDict["line"] as? Int,
           let column = locDict["column"] as? Int {
            creationLoc = CreationLocation(file: file, line: line, column: column, name: locDict["name"] as? String)
        }
        let isLocalProject = topLevelJson?["isLocalProject"] as? Bool
        return FlutterDebugInfo(
            widgetType: dict["widgetType"] as? String,
            widgetKey: dict["widgetKey"] as? String,
            renderObjectType: dict["renderObjectType"] as? String,
            constraints: dict["constraints"] as? String,
            constraintsTight: dict["constraintsTight"] as? Bool,
            constraintsUnbounded: dict["constraintsUnbounded"] as? Bool,
            flexFactor: dict["flexFactor"] as? Int,
            flexFit: dict["flexFit"] as? String,
            hasOverflow: dict["hasOverflow"] as? Bool,
            overflowAmount: dict["overflowAmount"] as? Double,
            isRepaintBoundary: dict["isRepaintBoundary"] as? Bool,
            hasKey: dict["hasKey"] as? Bool,
            keyType: dict["keyType"] as? String,
            semanticsId: dict["semanticsId"] as? Int,
            creationLocation: creationLoc,
            isLocalProject: isLocalProject
        )
    }

    private static func parseRect(_ dict: [String: Any]) -> RectPayload {
        RectPayload(
            x: safeDouble(dict["x"]),
            y: safeDouble(dict["y"]),
            width: safeDouble(dict["width"]),
            height: safeDouble(dict["height"])
        )
    }

    private static func timeoutHintItem() -> DisplayItem {
        DisplayItem(
            cls: "Flutter",
            oid: 0,
            frame: RectPayload(x: 0, y: 0, width: 0, height: 0),
            bounds: RectPayload(x: 0, y: 0, width: 0, height: 0),
            alpha: 1.0,
            isHidden: false,
            accessibilityIdentifier: nil,
            accessibilityLabel: nil,
            text: "[Flutter] Collection timed out (3s). Retry or check for deadlocks.",
            representedAsKeyWindow: nil,
            windowLevel: nil,
            click: nil, longClick: nil, enabled: nil, selected: nil, focused: nil,
            scrollable: nil, scrollDirection: nil,
            backgroundColor: nil, cornerRadius: nil,
            textColor: nil, textSize: nil, textFont: nil, textWeight: nil,
            textMaxLines: nil, textAlignment: nil,
            lineHeight: nil, lineSpacing: nil, lineCount: nil, truncated: nil,
            textInnerBoundsX: nil, textInnerBoundsY: nil,
            textInnerBoundsW: nil, textInnerBoundsH: nil,
            clipsToBounds: nil,
            scrollOffsetX: nil, scrollOffsetY: nil,
            contentWidth: nil, contentHeight: nil,
            contentInsetTop: nil, contentInsetLeft: nil,
            contentInsetBottom: nil, contentInsetRight: nil,
            safeAreaTop: nil, safeAreaLeft: nil, safeAreaBottom: nil, safeAreaRight: nil,
            elevation: nil, rotation: nil, scaleX: nil, scaleY: nil,
            borderWidth: nil, borderColor: nil,
            classChain: nil, memoryAddress: nil, hostViewController: nil,
            source: "flutter", virtual: true,
            associatedData: nil,
            subitems: []
        )
    }
}
