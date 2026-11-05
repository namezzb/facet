import Foundation

public struct WsRequest: Decodable, Equatable {
    public let type: String
    public let method: String
    public let tag: Int
}

public struct WsError: Encodable, Equatable {
    public let code: String
    public let message: String
}

public struct WsResponse<Result: Encodable>: Encodable {
    public let type: String
    public let tag: Int
    public let result: Result?
    public let error: WsError?

    public init(tag: Int, result: Result) {
        self.type = "response"
        self.tag = tag
        self.result = result
        self.error = nil
    }

    public init(tag: Int, error: WsError) {
        self.type = "response"
        self.tag = tag
        self.result = nil
        self.error = error
    }
}

public struct WsEventEnvelope<DataPayload: Encodable>: Encodable {
    public let type: String
    public let event: String
    public let data: DataPayload

    public init(event: String, data: DataPayload) {
        self.type = "event"
        self.event = event
        self.data = data
    }
}

struct ScreenCaptureBypassResponse: Encodable, Equatable {
    let ok: Bool
    let enabled: Bool
}

public struct GetDeviceInfoResult: Encodable, Equatable {
    public let deviceType: String
    public let deviceName: String?
    public let deviceModel: String
    public let modelIdentifier: String?
    public let osVersion: String
    public let appBundleId: String
    public let appVersion: String
    /// 集成 App 经 `Facet.setAppBuildId` 给的 CI 构建标识；没给就不报。
    public let appBuildId: String?
    public let screenWidth: Double
    public let screenHeight: Double
    public let screenScale: Double
    public let windowScreenFrame: RectPayload?
    public let sdkVersion: Int
    public let sdkPackageVersion: String?
    public let devicePluginRuntimeVersion: String?
    public let applicationDeviceId: String?
    public let stableDeviceId: String
    public let simulatorUdid: String?
    public let iosWallTsMs: Double?
    public let interfaceOrientation: String?
    public let applicationState: Int
    /// Key window 所属 UIScene 的激活状态。iPad 台前调度 / Split View 把 app 收进侧台后
    /// `applicationState` 仍是 active，只有该字段能区分焦点与侧台；nil = 非 UIKit / 无法确定。
    public let sceneActivationState: String?

    public init(
        deviceType: String,
        deviceModel: String,
        deviceName: String? = nil,
        modelIdentifier: String? = nil,
        osVersion: String,
        appBundleId: String,
        appVersion: String,
        appBuildId: String? = nil,
        screenWidth: Double,
        screenHeight: Double,
        screenScale: Double,
        windowScreenFrame: RectPayload? = nil,
        sdkVersion: Int,
        devicePluginRuntimeVersion: String? = DevicePluginRuntime.runtimeVersion,
        applicationDeviceId: String? = nil,
        stableDeviceId: String = "",
        simulatorUdid: String? = nil,
        iosWallTsMs: Double? = nil,
        interfaceOrientation: String? = nil,
        applicationState: Int,
        sceneActivationState: String? = nil
    ) {
        self.deviceType = deviceType
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        self.modelIdentifier = modelIdentifier
        self.osVersion = osVersion
        self.appBundleId = appBundleId
        self.appVersion = appVersion
        self.appBuildId = appBuildId
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.screenScale = screenScale
        self.windowScreenFrame = windowScreenFrame
        self.sdkVersion = sdkVersion
        self.sdkPackageVersion = SDKPackageVersion.current
        self.devicePluginRuntimeVersion = devicePluginRuntimeVersion
        self.applicationDeviceId = applicationDeviceId
        self.stableDeviceId = stableDeviceId
        self.simulatorUdid = simulatorUdid
        self.iosWallTsMs = iosWallTsMs
        self.interfaceOrientation = interfaceOrientation
        self.applicationState = applicationState
        self.sceneActivationState = sceneActivationState
    }
}

public struct GetScreenshotResult: Encodable, Equatable {
    public let base64: String
    public let width: Double
    public let height: Double
    public let format: String
}

public struct HierarchySnapshotResult: Encodable, Equatable {
    public let appInfo: HierarchyAppInfo
    public let displayItems: [DisplayItem]
    public let sharedAssociatedData: [String: [String: JSONValue]]?
    /// Key window 在物理屏坐标系里的 frame（含窗口偏移）。全屏时 = 屏幕；
    /// Stage Manager/Split View 等窄窗时给出窗口在整屏中的位置，供服务端把
    /// window-local 视图树平移到设备截图坐标系。nil = 无法确定（老 SDK / 非 UIKit）。
    public let windowScreenFrame: RectPayload?
    /// Key window 所属 scene 的激活状态：`foregroundActive` / `foregroundInactive` /
    /// `background` / `unattached`。
    ///
    /// ⚠ 只有反向可信：`background` / `unattached` 说明这棵树不是当前屏幕内容。
    /// `foregroundActive` **证明不了**它是焦点画面——2026-09-18 iPadOS 26.6.1 真机实测，
    /// 台前调度侧台的 app 仍报 `foregroundActive`（详见 WebSocketServer 里
    /// `keyWindowSceneActivationState` 的注释）。nil = 拿不到（非 UIKit）。
    public let sceneActivationState: String?
    /// 这棵树的**内容就绪度**（planning/245）：`ready` / `warming`（还没就绪，退避重试）/
    /// `empty`（就绪了，这一页确实没有可见元素）。
    ///
    /// 只有 SDK 自己分得清后两者——服务端看到的都是 `displayItems: []` 加一次成功返回，
    /// 于是只能靠轮询加经验阈值猜（245 §7.2 实测时拿的是 `refCount > 100`）。
    /// nil = 拿不到（非 UIKit 构建），服务端落 `unknown` 且不做任何推断。
    public let treeReadiness: String?
    /// 这次采集各阶段的**实测**毫秒数（`totalBuildMs` / `mainQueueMs` /
    /// `mainAndTraversalMs` / `webPrefetchMs`）。没跑的阶段**缺席**，不记 0 ——
    /// minimal 模式不做 prefetch，于是没有 `webPrefetchMs`。外层异步包装在
    /// 主线程构建返回后补齐自己那几段，所以这里是 var。
    public var captureDiagnostics: [String: JSONValue]?
    /// 本采集器的**状态口径声明**（planning/314 §3.3）：每个 state 字段是 `full`
    /// （真假都报，缺席即不适用）/ `positive-only`（只报 true）/ `negative-only` /
    /// `absent`（压根不采）。
    ///
    /// 谁采集谁声明。没有它，下游面对「键缺席」只能按字段名硬编码猜，而这个猜法在三端上
    /// 各不相同 —— `{clickable:false}` 因此在不同链路上置信度天差地别却无人察觉。
    /// 由 SDK 自报而不是服务端查表，是为了让口径跟着采集实现一起走：这里改了判据，
    /// 声明就跟着改，不会与服务端的表脱节。
    public let stateCoverage: [String: String]?

    public init(
        appInfo: HierarchyAppInfo,
        displayItems: [DisplayItem],
        sharedAssociatedData: [String: [String: JSONValue]]? = nil,
        windowScreenFrame: RectPayload? = nil,
        sceneActivationState: String? = nil,
        treeReadiness: String? = nil,
        captureDiagnostics: [String: JSONValue]? = nil,
        stateCoverage: [String: String]? = FacetStateCoverage.uiKit
    ) {
        let bounded = boundHierarchyItemsForEncoding(displayItems)
        self.appInfo = appInfo
        self.displayItems = bounded.items
        self.sharedAssociatedData = sharedAssociatedData
        self.windowScreenFrame = windowScreenFrame
        self.sceneActivationState = sceneActivationState
        self.treeReadiness = treeReadiness
        var diagnostics = captureDiagnostics
        if diagnostics != nil || bounded.truncatedBranchCount > 0 {
            var resolved = diagnostics ?? [:]
            resolved["nodeCount"] = .number(Double(bounded.nodeCount))
            resolved["treeDepth"] = .number(Double(bounded.maxTreeDepth))
            if resolved["ivarTraceScope"] != nil {
                resolved["ivarTracedNodes"] = .number(Double(bounded.tracedNodeCount))
            }
            if bounded.truncatedBranchCount > 0 {
                resolved["treeDepthLimit"] = .number(Double(hierarchyEncodingMaxLevels))
                resolved["treeDepthTruncatedBranches"] = .number(Double(bounded.truncatedBranchCount))
            }
            diagnostics = resolved
        }
        self.captureDiagnostics = diagnostics
        self.stateCoverage = stateCoverage
    }
}

/// iOS SDK 的状态口径（planning/314 §3.3）。每一档都对应 `WebSocketServer.displayItem` 里的
/// 实际判据，改判据时**必须**同步改这里：
///
/// - `clickable` / `longClickable` / `scrollable` / `selected` 是 `成立 ? true : nil`，只报正例；
/// - `enabled` 是 `isControl ? isEnabled : nil` —— UIControl 上真假都给，非 UIControl 本就没有
///   这个概念，属于「缺席即不适用」的 `full`；
/// - `focused` / `focusable` 无条件给真假；
/// - `editable` / `editing` 只在文本控件上有，同样是 `full`；
/// - `checked` 这条链路完全不采。
public enum FacetStateCoverage {
    public static let uiKit: [String: String] = [
        "clickable": "positive-only",
        "longClickable": "positive-only",
        "scrollable": "positive-only",
        "horizontalScroll": "full", // scrollDirection carries both horizontal and vertical observations
        "selected": "positive-only",
        "enabled": "full",
        "focused": "full",
        "focusable": "full",
        "editable": "full",
        "editing": "full",
        "checked": "absent",
    ]
}

public struct HierarchyAppInfo: Encodable, Equatable {
    public let deviceType: String
    public let screenScale: Double
    public let appState: String?
    public let appStateContext: [String: JSONValue]?

    public init(
        deviceType: String,
        screenScale: Double,
        appState: String?,
        appStateContext: [String: JSONValue]? = nil
    ) {
        self.deviceType = deviceType
        self.screenScale = screenScale
        self.appState = appState
        self.appStateContext = appStateContext
    }
}

public struct DisplayItem: Encodable, Equatable {
    public var paintEvidence: [String: JSONValue]? = nil
    public var visibilityScope: String? = nil
    public var domEvidence: [String: JSONValue]? = nil
    public var renderEvidence: [String: JSONValue]? = nil
    public var touchDispatch: [String: JSONValue]? = nil
    public var inputWindowGroup: [String: JSONValue]? = nil
    /// 采集端明确知道的节点类型（虚拟节点由业务采集器给出，planning/268 §11）；nil 时 gateway 按类名推断。
    public var kind: String? = nil
    /// 图片地址（kind 是 image 时）。
    public var imgUrl: String? = nil
    /// 图片名：UIImageView 的图是按名字从 asset catalog / bundle 取的时候带（网络图、解码出来的图没有）。
    public var imgName: String? = nil
    /// 持有者溯源（planning/65）。`Facet.ivarTraceScope != .off` 且 full 模式下，被 App 类的 ivar 持有的节点才带。
    public var ivarTraces: [IvarTrace]? = nil
    /// 原始 ObjC runtime 类身份，保留 Swift nested/private mangling；展示与 selector 仍用原字段。
    public var qualifiedClassName: String? = nil
    public var qualifiedClassChain: [String]? = nil
    public var qualifiedHostViewController: String? = nil
    public let cls: String
    /// 仅用于视图树展示；节点类型与自动化语义仍以 cls 为准。
    public let displayName: String?
    public let oid: Int
    public let frame: RectPayload
    public let bounds: RectPayload
    public let alpha: Double
    public let isHidden: Bool
    public let accessibilityIdentifier: String?
    public let accessibilityLabel: String?
    public let text: String?
    public let representedAsKeyWindow: Bool?
    public let windowLevel: Double?
    public let click: Bool?
    public let longClick: Bool?
    public let enabled: Bool?
    public let selected: Bool?
    public let focused: Bool?
    public let focusable: Bool?
    public let editable: Bool?
    public let editing: Bool?
    public let placeholder: String?
    public let value: String?
    public let scrollable: Bool?
    public let scrollDirection: String?
    public let backgroundColor: String?
    public let cornerRadius: Double?
    public let textColor: String?
    public let textSize: Double?
    public let textFont: String?
    public let textWeight: Int?
    public let textMaxLines: Int?
    public let textAlignment: String?
    public let lineHeight: Double?
    public let lineSpacing: Double?
    public let lineCount: Int?
    public let truncated: Bool?
    public let textInnerBoundsX: Double?
    public let textInnerBoundsY: Double?
    public let textInnerBoundsW: Double?
    public let textInnerBoundsH: Double?
    public let clipsToBounds: Bool?
    public let scrollOffsetX: Double?
    public let scrollOffsetY: Double?
    public let contentWidth: Double?
    public let contentHeight: Double?
    public let contentInsetTop: Double?
    public let contentInsetLeft: Double?
    public let contentInsetBottom: Double?
    public let contentInsetRight: Double?
    public let safeAreaTop: Double?
    public let safeAreaLeft: Double?
    public let safeAreaBottom: Double?
    public let safeAreaRight: Double?
    // planning/290 §13（2026-09-03）—— **iOS 不发 padding* / margin***，字段一并删掉。
    // 不是「暂时没接线」：margin 在 UIKit 上不存在（间距是约束不是属性），padding 曾拿
    // layoutMargins 顶过，实测混着安全区、不等于开发者写的内边距，已撤。
    // 别留一个恒为 nil 的字段假装有（290 §8.2 的老教训）。根因与替代方向见
    // WebSocketServer.swift 里 iosElevation 上方那段墓碑注释。
    public let elevation: Double?
    public let rotation: Double?
    public let scaleX: Double?
    public let scaleY: Double?
    public let borderWidth: Double?
    public let borderColor: String?
    public let classChain: [String]?
    public let memoryAddress: String?
    public let hostViewController: String?
    public let source: String?
    public let virtual: Bool?
    public let flutterDebug: FlutterDebugInfo?
    public let properties: [String: JSONValue]?
    public let webviewDebug: [String: String]?
    public let associatedData: ViewAssociatedData?
    public let associatedDataScope: String?
    public internal(set) var subitems: [DisplayItem]

    public init(
        cls: String, oid: Int, frame: RectPayload, bounds: RectPayload,
        alpha: Double, isHidden: Bool,
        accessibilityIdentifier: String?, accessibilityLabel: String?, text: String?,
        representedAsKeyWindow: Bool?, windowLevel: Double?,
        click: Bool?, longClick: Bool?, enabled: Bool?, selected: Bool?, focused: Bool?,
        scrollable: Bool?, scrollDirection: String?,
        backgroundColor: String?, cornerRadius: Double?,
        textColor: String?, textSize: Double?, textFont: String?, textWeight: Int?,
        textMaxLines: Int?, textAlignment: String?,
        lineHeight: Double?, lineSpacing: Double?, lineCount: Int?, truncated: Bool?,
        textInnerBoundsX: Double?, textInnerBoundsY: Double?,
        textInnerBoundsW: Double?, textInnerBoundsH: Double?,
        clipsToBounds: Bool?,
        scrollOffsetX: Double?, scrollOffsetY: Double?,
        contentWidth: Double?, contentHeight: Double?,
        contentInsetTop: Double?, contentInsetLeft: Double?,
        contentInsetBottom: Double?, contentInsetRight: Double?,
        safeAreaTop: Double?, safeAreaLeft: Double?,
        safeAreaBottom: Double?, safeAreaRight: Double?,
        elevation: Double?, rotation: Double?, scaleX: Double?, scaleY: Double?,
        borderWidth: Double?, borderColor: String?,
        classChain: [String]?, memoryAddress: String?, hostViewController: String?,
        source: String?, virtual: Bool?, flutterDebug: FlutterDebugInfo? = nil,
        properties: [String: JSONValue]? = nil,
        webviewDebug: [String: String]? = nil,
        associatedData: ViewAssociatedData?,
        associatedDataScope: String? = nil,
        subitems: [DisplayItem],
        displayName: String? = nil,
        focusable: Bool? = nil, editable: Bool? = nil, editing: Bool? = nil, placeholder: String? = nil, value: String? = nil, visibilityScope: String? = nil
    ) {
        self.cls = cls; self.displayName = displayName
        self.oid = oid; self.frame = frame; self.bounds = bounds
        self.alpha = alpha; self.isHidden = isHidden; self.visibilityScope = visibilityScope
        self.accessibilityIdentifier = accessibilityIdentifier
        self.accessibilityLabel = accessibilityLabel; self.text = text
        self.representedAsKeyWindow = representedAsKeyWindow; self.windowLevel = windowLevel
        self.click = click; self.longClick = longClick; self.enabled = enabled
        self.selected = selected; self.focused = focused
        self.focusable = focusable; self.editable = editable; self.editing = editing; self.placeholder = placeholder; self.value = value
        self.scrollable = scrollable; self.scrollDirection = scrollDirection
        self.backgroundColor = backgroundColor; self.cornerRadius = cornerRadius
        self.textColor = textColor; self.textSize = textSize
        self.textFont = textFont; self.textWeight = textWeight
        self.textMaxLines = textMaxLines; self.textAlignment = textAlignment
        self.lineHeight = lineHeight; self.lineSpacing = lineSpacing
        self.lineCount = lineCount; self.truncated = truncated
        self.textInnerBoundsX = textInnerBoundsX; self.textInnerBoundsY = textInnerBoundsY
        self.textInnerBoundsW = textInnerBoundsW; self.textInnerBoundsH = textInnerBoundsH
        self.clipsToBounds = clipsToBounds
        self.scrollOffsetX = scrollOffsetX; self.scrollOffsetY = scrollOffsetY
        self.contentWidth = contentWidth; self.contentHeight = contentHeight
        self.contentInsetTop = contentInsetTop; self.contentInsetLeft = contentInsetLeft
        self.contentInsetBottom = contentInsetBottom; self.contentInsetRight = contentInsetRight
        self.safeAreaTop = safeAreaTop; self.safeAreaLeft = safeAreaLeft
        self.safeAreaBottom = safeAreaBottom; self.safeAreaRight = safeAreaRight
        self.elevation = elevation; self.rotation = rotation
        self.scaleX = scaleX; self.scaleY = scaleY
        self.borderWidth = borderWidth; self.borderColor = borderColor
        self.classChain = classChain; self.memoryAddress = memoryAddress
        self.hostViewController = hostViewController
        self.source = source; self.virtual = virtual; self.flutterDebug = flutterDebug
        self.properties = properties
        self.webviewDebug = webviewDebug
        self.associatedData = associatedData
        self.associatedDataScope = associatedDataScope
        self.subitems = subitems
    }

    /// 软键盘合成节点:跨进程键盘不在应用视图树里,按键盘 frame(屏幕 points,与其它
    /// displayItem 同空间)合成一个顶层不透明叶子。cls="SoftKeyboard" + virtual=true;
    /// server 按 className 约定补 occluder/contentUnavailable/synthetic。
    static func softKeyboard(frame: RectPayload, oid: Int, frameSource: KeyboardFrameSource) -> DisplayItem {
        DisplayItem(
            cls: "SoftKeyboard", oid: oid, frame: frame,
            bounds: RectPayload(x: 0, y: 0, width: frame.width, height: frame.height),
            alpha: 1, isHidden: false,
            accessibilityIdentifier: nil, accessibilityLabel: "软键盘", text: nil,
            representedAsKeyWindow: nil, windowLevel: nil,
            // 314 §3.1/§3.5 —— 这些状态原本写死 false。键盘是**跨进程**的,我们既没有
            // 观测过它的按键也观测不到,写 false 等于向下游断言「键盘明确不可点击」,
            // 而正确的事实是「未采集」:键缺席。它不可点的真正依据是 server 按 className
            // 补的 contentUnavailable / occluder,不是这里编出来的 false。
            click: nil, longClick: nil, enabled: nil, selected: nil, focused: nil,
            scrollable: nil, scrollDirection: nil,
            backgroundColor: nil, cornerRadius: nil,
            textColor: nil, textSize: nil, textFont: nil, textWeight: nil,
            textMaxLines: nil, textAlignment: nil,
            lineHeight: nil, lineSpacing: nil, lineCount: nil, truncated: nil,
            textInnerBoundsX: nil, textInnerBoundsY: nil, textInnerBoundsW: nil, textInnerBoundsH: nil,
            clipsToBounds: nil, scrollOffsetX: nil, scrollOffsetY: nil,
            contentWidth: nil, contentHeight: nil,
            contentInsetTop: nil, contentInsetLeft: nil, contentInsetBottom: nil, contentInsetRight: nil,
            safeAreaTop: nil, safeAreaLeft: nil, safeAreaBottom: nil, safeAreaRight: nil,
            elevation: nil, rotation: nil, scaleX: nil, scaleY: nil,
            borderWidth: nil, borderColor: nil,
            classChain: nil, memoryAddress: nil, hostViewController: nil,
            source: "keyboard-window", virtual: true,
            properties: ["keyboardFrameSource": .string(frameSource.rawValue)],
            associatedData: nil,
            subitems: []
        )
    }
}

/// JSONEncoder recursively enters every `DisplayItem.subitems` array and uses substantially more
/// stack per level than the collectors themselves. UIKit, WebView and business collectors each
/// enforce a local depth cap, but a collector subtree is mounted below its UIKit host: their depths
/// therefore add up. Bound the final wire tree once, after composition and before every transport
/// encodes it, so a deeply nested room cannot overflow the SDK thread stack.
/// A 512 KiB worker-stack regression test reproduced the crash at 48 levels; on the iOS 27.1 simulator
/// (Debug) 32 levels overflow it too, so tree payloads are now encoded on a dedicated thread with an
/// explicit stack (`MessageCodec.encodeOnTreeStack`). 32 stays as the wire-tree depth for meaningful UI.
let hierarchyEncodingMaxLevels = 32

struct HierarchyEncodingBoundResult {
    let items: [DisplayItem]
    let nodeCount: Int
    let maxTreeDepth: Int
    let tracedNodeCount: Int
    let truncatedBranchCount: Int
}

func boundHierarchyItemsForEncoding(
    _ items: [DisplayItem],
    maxLevels: Int = hierarchyEncodingMaxLevels
) -> HierarchyEncodingBoundResult {
    let limit = max(1, maxLevels)
    var nodeCount = 0
    var maxTreeDepth = 0
    var tracedNodeCount = 0
    var truncatedBranchCount = 0

    func bound(_ item: DisplayItem, level: Int) -> DisplayItem {
        nodeCount += 1
        maxTreeDepth = max(maxTreeDepth, level)
        if item.ivarTraces?.isEmpty == false { tracedNodeCount += 1 }

        var result = item
        if level >= limit {
            if !result.subitems.isEmpty { truncatedBranchCount += 1 }
            result.subitems = []
        } else {
            result.subitems = result.subitems.map { bound($0, level: level + 1) }
        }
        return result
    }

    return HierarchyEncodingBoundResult(
        items: items.map { bound($0, level: 1) },
        nodeCount: nodeCount,
        maxTreeDepth: maxTreeDepth,
        tracedNodeCount: tracedNodeCount,
        truncatedBranchCount: truncatedBranchCount
    )
}

public struct ViewDetailResult: Encodable, Equatable {
    public let view: DisplayItem?
}

extension ViewDetailResult: DisplayTreePayload {}
extension HierarchySnapshotResult: DisplayTreePayload {}

public struct GetViewScreenshotsResult: Encodable, Equatable {
    public let accepted: Bool
    public let totalCount: Int
}

public struct ViewScreenshotEventPayload: Encodable, Equatable {
    public let oid: Int
    public let task: String
    public let base64: String
    public let width: Double
    public let height: Double
    public let format: String
    public let index: Int
    public let totalCount: Int
}

public struct FlutterDebugInfo: Encodable, Equatable {
    public let widgetType: String?
    public let widgetKey: String?
    public let renderObjectType: String?
    public let constraints: String?
    public let constraintsTight: Bool?
    public let constraintsUnbounded: Bool?
    public let flexFactor: Int?
    public let flexFit: String?
    public let hasOverflow: Bool?
    public let overflowAmount: Double?
    public let isRepaintBoundary: Bool?
    public let hasKey: Bool?
    public let keyType: String?
    public let semanticsId: Int?
    public let creationLocation: CreationLocation?
    public let isLocalProject: Bool?

    public init(
        widgetType: String? = nil, widgetKey: String? = nil,
        renderObjectType: String? = nil, constraints: String? = nil,
        constraintsTight: Bool? = nil, constraintsUnbounded: Bool? = nil,
        flexFactor: Int? = nil, flexFit: String? = nil,
        hasOverflow: Bool? = nil, overflowAmount: Double? = nil,
        isRepaintBoundary: Bool? = nil, hasKey: Bool? = nil,
        keyType: String? = nil, semanticsId: Int? = nil,
        creationLocation: CreationLocation? = nil, isLocalProject: Bool? = nil
    ) {
        self.widgetType = widgetType; self.widgetKey = widgetKey
        self.renderObjectType = renderObjectType; self.constraints = constraints
        self.constraintsTight = constraintsTight; self.constraintsUnbounded = constraintsUnbounded
        self.flexFactor = flexFactor; self.flexFit = flexFit
        self.hasOverflow = hasOverflow; self.overflowAmount = overflowAmount
        self.isRepaintBoundary = isRepaintBoundary; self.hasKey = hasKey
        self.keyType = keyType; self.semanticsId = semanticsId
        self.creationLocation = creationLocation; self.isLocalProject = isLocalProject
    }
}

public struct CreationLocation: Encodable, Equatable {
    public let file: String
    public let line: Int
    public let column: Int
    public let name: String?

    public init(file: String, line: Int, column: Int, name: String? = nil) {
        self.file = file; self.line = line; self.column = column; self.name = name
    }
}

public struct RawCommandResult: Encodable, Equatable {
    public let ok: Bool
    public let command: String
    public let content: String
    public let contentType: String
}

public struct RectPayload: Encodable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

public struct InputCommandResult: Encodable, Equatable {
    public let success: Bool
    public let guardPassed: Bool?
    public let expected: RuntimeNodeIdentity?
    public let got: RuntimeNodeIdentity?
    public let backend: String?

    public init(success: Bool, guardPassed: Bool? = nil, expected: RuntimeNodeIdentity? = nil, got: RuntimeNodeIdentity? = nil, backend: String? = nil) {
        self.success = success
        self.guardPassed = guardPassed
        self.expected = expected
        self.got = got
        self.backend = backend
    }
}

public struct HitFramePayload: Encodable, Equatable {
    public let x: Double
    public let y: Double
    public let w: Double
    public let h: Double
}

public struct RuntimeNodeIdentity: Encodable, Equatable {
    public let runtimeId: String
    public let className: String?
    public let frame: HitFramePayload?
    public let accessibilityId: String?
    public let text: String?

    public init(runtimeId: String, className: String? = nil, frame: HitFramePayload? = nil, accessibilityId: String? = nil, text: String? = nil) {
        self.runtimeId = runtimeId
        self.className = className
        self.frame = frame
        self.accessibilityId = accessibilityId
        self.text = text
    }
}

public struct SelectViewResult: Encodable, Equatable {
    public let ok: Bool
    public let cleared: Bool?
    public let selected: SelectedViewIdentity?
    public let error: String?

    public init(ok: Bool, cleared: Bool? = nil, selected: SelectedViewIdentity? = nil, error: String? = nil) {
        self.ok = ok
        self.cleared = cleared
        self.selected = selected
        self.error = error
    }
}

public struct SelectedViewIdentity: Encodable, Equatable {
    public let runtimeId: String
    public let oid: Int
    public let className: String
    public let frame: RectPayload
}

public struct SetTouchVisualizerResult: Encodable, Equatable {
    public let ok: Bool
    public let enabled: Bool
    public let mode: String
}

public struct EventsResult: Encodable, Equatable {
    public let events: [SDKEvent]
}

public struct StartLiveViewResult: Encodable, Equatable {
    public let ok: Bool
    public let sessionId: String
    public let streamBackend: String?
    public let codec: String?
    public let capabilities: [String]?
}

public struct StopLiveViewResult: Encodable, Equatable {
    public let ok: Bool
    public let framesSent: Int
}

public struct OkResult: Encodable, Equatable {
    public let ok: Bool
}

public struct SetOrientationResult: Encodable, Equatable {
    public let ok: Bool
    public let orientation: String
    public let error: String?
}

// MARK: - hitTestAndHighlightAtPoint

public struct HitTestAnnotationEntry: Encodable, Equatable {
    public let runtimeId: String?
    public let nativeOid: Int?
    // stablePath 不再上报（331 §Phase 1）：core 早已不调 hitTestAndHighlightAtPoint，
    // 这条路径三端各算一遍却没有任何消费者。节点定位用 runtimeId / nativeOid。
    public let className: String?
    public let frame: HitFramePayload?
    public let text: String?
    public let accessibilityId: String?
    public let source: String?
    public let backendNodeId: String?

    public init(runtimeId: String? = nil, nativeOid: Int? = nil, className: String? = nil, frame: HitFramePayload? = nil, text: String? = nil, accessibilityId: String? = nil, source: String? = nil, backendNodeId: String? = nil) {
        self.runtimeId = runtimeId
        self.nativeOid = nativeOid
        self.className = className
        self.frame = frame
        self.text = text
        self.accessibilityId = accessibilityId
        self.source = source
        self.backendNodeId = backendNodeId
    }
}

public struct HitTestAndHighlightAtPointResult: Encodable, Equatable {
    public let ok: Bool
    public let target: HitTestAnnotationEntry?
    public let hitStack: [HitTestAnnotationEntry]?
    public let highlighted: Bool
    public let error: String?

    public init(ok: Bool, target: HitTestAnnotationEntry? = nil, hitStack: [HitTestAnnotationEntry]? = nil, highlighted: Bool, error: String? = nil) {
        self.ok = ok
        self.target = target
        self.hitStack = hitStack
        self.highlighted = highlighted
        self.error = error
    }
}
