package com.facet.sdk.transport

import com.facet.sdk.DevicePluginRuntime
import org.json.JSONObject

data class WsRequest(
    val type: String,
    val method: String,
    val tag: Int,
    val params: JSONObject?,
)

data class GetDeviceInfoResult(
    val deviceType: String,
    val deviceName: String? = null,
    val deviceModel: String,
    val modelIdentifier: String? = null,
    val osVersion: String,
    val appBundleId: String,
    val appVersion: String,
    /** 集成 App 经 [com.facet.sdk.Facet.setAppBuildId] 给的 CI 构建标识；没给就不报。 */
    val appBuildId: String? = null,
    val screenWidth: Int,
    val screenHeight: Int,
    val screenScale: Float,
    /** app 窗口在显示屏坐标系里的 frame（dp）。`screenWidth/Height` 是显示屏，窗口看这里（planning/208）。 */
    val windowScreenFrame: RectPayload? = null,
    val sdkVersion: Int,
    /** SDK 包版本（build.gradle 的 `version`）。`sdkVersion` 是线协议版本，不是它。 */
    val sdkPackageVersion: String = com.facet.sdk.BuildConfig.SDK_PACKAGE_VERSION,
    val devicePluginRuntimeVersion: String? = DevicePluginRuntime.RUNTIME_VERSION,
    val applicationDeviceId: String? = null,
    val stableDeviceId: String = "",
    val applicationState: Int,
)

data class GetScreenshotResult(
    val base64: String,
    val width: Int,
    val height: Int,
    val format: String,
)

data class HierarchySnapshotResult(
    val appInfo: HierarchyAppInfo,
    val displayItems: List<DisplayItem>,
    val sharedAssociatedData: Map<String, Map<String, Any?>>? = null,
    val windowScreenFrame: RectPayload? = null,
    val captureDiagnostics: Map<String, Any?>? = null,
    /**
     * 这棵树的**内容就绪度**（planning/245）：`ready` / `warming`（窗口层级还没建起来，
     * 退避重试）/ `empty`（层级建好了，这一页确实没有可见元素）。
     *
     * 只有 SDK 自己分得清后两者 —— 服务端看到的都是空 displayItems + 一次成功返回。
     * 分不出来时**不报**（null），服务端落 `unknown` 且不做任何推断。
     */
    val treeReadiness: String? = null,
    /**
     * 本采集器的**状态口径声明**（planning/314 §3.3）。谁采集谁声明，口径跟着采集实现走。
     * 默认就是 [FacetStateCoverage.viewTree]；调用方一般不用传。
     */
    val stateCoverage: Map<String, String>? = FacetStateCoverage.viewTree,
)

/**
 * Android SDK 的状态口径（planning/314 §3.3）。每一档都对应 `WebSocketServer.displayItem`
 * 里的实际判据，改判据时**必须**同步改这里。
 *
 * 这条链路是六条里最接近 `full` 的一条 —— 直接读 `View` 的属性，真假都报。例外只有三个：
 * `horizontalScroll` 从 scrollDirection 派生、只在可滚动节点上出现；`editing` 这个字段
 * Android 侧压根没有（iOS 与鸿蒙有）；`checked` 只在实现 Checkable 的节点上读取
 * isChecked，非 Checkable 节点省略，不从 View.isSelected 推断勾选状态。
 */
object FacetStateCoverage {
    @JvmField
    val viewTree: Map<String, String> = mapOf(
        "clickable" to "full",
        "longClickable" to "full",
        "scrollable" to "full",
        "horizontalScroll" to "full", // scrollDirection carries horizontal and vertical observations
        "enabled" to "full",
        "selected" to "full",
        "focused" to "full",
        "focusable" to "full",
        "editable" to "full",
        "editing" to "absent",
        "checked" to "full",
    )
}

data class HierarchyAppInfo(
    val deviceType: String,
    val screenScale: Float,
    val appState: String,
    val appStateContext: JSONObject? = null,
)

data class DisplayItem(
    val cls: String,
    val oid: Int,
    val frame: RectPayload,
    val bounds: RectPayload,
    val alpha: Float,
    val isHidden: Boolean,
    val accessibilityIdentifier: String?,
    val accessibilityLabel: String?,
    val text: String?,
    /**
     * 交互状态一律三态（planning/314 §3.1）：`true` / `false` 是观测，`null` 是**未采集**，
     * 到 wire 上表现为键缺席。
     *
     * 这五个字段原本是非空 `Boolean`。Android 原生遍历总能给出真值，所以主链路上看不出问题；
     * 但 Flutter / WebView 子树走的是同一个 `DisplayItem`，而 Dart 侧刻意「不写即未知」——
     * 类型不可空逼得 bridge 层用 `?: false` / `?: true` 把三态补平，`selected` 更是
     * Dart 根本不发却被补成 `false`。表达不了未知，就只能编一个值出来。
     */
    val click: Boolean? = null,
    val longClick: Boolean? = null,
    val enabled: Boolean? = null,
    val selected: Boolean? = null,
    val checked: Boolean? = null,
    val focused: Boolean? = null,
    val focusable: Boolean? = null,
    val editable: Boolean? = null,
    val placeholder: String? = null,
    val scrollable: Boolean? = null,
    val scrollDirection: String?,
    /**
     * 进度类控件的当前值（planning/233 问题 9）。
     *
     * 原生进度控件直接读取 progress/min/max（RatingBar 使用星数）；自定义控件通过
     * RangeValueRegistry 注册轻量读取器。普通 View 不初始化无障碍节点探测 RangeInfo，
     * 避免反复遍历视图树阻塞主线程。缺它的代价很具体：播放画面渲在 TextureView 里、
     * 内容不进视图树，于是"播放在推进"这件事在黑盒下无处可读，
     * 使用者只能退回"相邻帧截图 RMSE"（两张全屏截图 + 一次 ImageMagick，约 2s）。
     */
    val value: String? = null,
    val backgroundColor: String?,
    val cornerRadius: Float?,
    val textColor: String?,
    val textSize: Float?,
    val textFont: String?,
    val textWeight: Int?,
    val textMaxLines: Int?,
    val textAlignment: String?,
    val lineHeight: Float?,
    val lineSpacing: Float?,
    val lineCount: Int?,
    val truncated: Boolean?,
    val textInnerBoundsX: Float?,
    val textInnerBoundsY: Float?,
    val textInnerBoundsW: Float?,
    val textInnerBoundsH: Float?,
    val clipsToBounds: Boolean?,
    val scrollOffsetX: Float?,
    val scrollOffsetY: Float?,
    val contentWidth: Float?,
    val contentHeight: Float?,
    val contentInsetTop: Float?,
    val contentInsetLeft: Float?,
    val contentInsetBottom: Float?,
    val contentInsetRight: Float?,
    val safeAreaTop: Float?,
    val safeAreaLeft: Float?,
    val safeAreaBottom: Float?,
    val safeAreaRight: Float?,
    // planning/290 Phase 2 —— 每个 View 自己的 padding，以及父容器 LayoutParams 上的 margin。
    // 带默认值 null：现有 5 个构造点里只有真实遍历那个会填，其余保持原样不用改。
    val paddingTop: Float? = null,
    val paddingLeft: Float? = null,
    val paddingBottom: Float? = null,
    val paddingRight: Float? = null,
    val marginTop: Float? = null,
    val marginLeft: Float? = null,
    val marginBottom: Float? = null,
    val marginRight: Float? = null,
    val elevation: Float?,
    val rotation: Float?,
    val scaleX: Float?,
    val scaleY: Float?,
    val borderWidth: Float?,
    val borderColor: String?,
    val classChain: List<String>?,
    val hostViewController: String?,
    val source: String? = null,
    val virtual: Boolean? = null,
    /** 采集端明确知道的节点类型（虚拟节点由采集器给出）；null 时 gateway 按类名推断。 */
    val kind: String? = null,
    /** 图片地址（kind 是 image 时）。 */
    val imgUrl: String? = null,
    val flutterDebug: FlutterDebugInfo? = null,
    val properties: Map<String, Any?>? = null,
    val webviewDebug: Map<String, String>? = null,
    val associatedData: List<com.facet.sdk.AssociatedDataCategory>? = null,
    val associatedDataScope: String? = null,
    val representedAsKeyWindow: Boolean? = null,
    val windowLevel: Float? = null,
    val paintEvidence: com.facet.sdk.paint.PaintEvidence? = null,
    val windowInputIdentity: org.json.JSONObject? = null,
    val touchDispatch: org.json.JSONObject? = null,
    val visibilityScope: String? = null,
    val domEvidence: org.json.JSONObject? = null,
    val renderEvidence: org.json.JSONObject? = null,
    /** 持有者溯源（planning/65）。`Facet.ivarTraceScope != OFF` 且 full 模式下，被 App 类的字段持有的节点才带。 */
    val ivarTraces: List<com.facet.sdk.IvarTrace>? = null,
    val subitems: List<DisplayItem>,
)

data class FlutterDebugInfo(
    val widgetType: String? = null,
    val widgetKey: String? = null,
    val renderObjectType: String? = null,
    val constraints: String? = null,
    val constraintsTight: Boolean? = null,
    val constraintsUnbounded: Boolean? = null,
    val flexFactor: Int? = null,
    val flexFit: String? = null,
    val hasOverflow: Boolean? = null,
    val overflowAmount: Float? = null,
    val isRepaintBoundary: Boolean? = null,
    val hasKey: Boolean? = null,
    val keyType: String? = null,
    val semanticsId: Int? = null,
    val creationLocation: CreationLocation? = null,
    val isLocalProject: Boolean? = null,
)

data class CreationLocation(
    val file: String,
    val line: Int,
    val column: Int,
    val name: String? = null,
)

data class RectPayload(
    val x: Double,
    val y: Double,
    val width: Double,
    val height: Double,
)

data class HitFramePayload(
    val x: Double,
    val y: Double,
    val w: Double,
    val h: Double,
)

data class RuntimeNodeIdentity(
    val runtimeId: String,
    val className: String? = null,
    val frame: HitFramePayload? = null,
    val accessibilityId: String? = null,
    val text: String? = null,
)

data class InputMismatch(
    val expected: RuntimeNodeIdentity,
    val got: RuntimeNodeIdentity,
    val reason: String? = null,
)

data class InputCommandResult(
    val success: Boolean,
    val guardPassed: Boolean? = null,
    val expected: RuntimeNodeIdentity? = null,
    val got: RuntimeNodeIdentity? = null,
    val mismatch: InputMismatch? = null,
)

data class StartLiveViewResult(
    val ok: Boolean,
    val sessionId: String,
    val streamBackend: String?,
    val codec: String? = null,
    val capabilities: List<String>? = null,
)

data class StopLiveViewResult(
    val ok: Boolean,
    val framesSent: Int,
)
