package com.facet.sdk.virtualview

data class VirtualViewCollectorDescriptor(
    val id: String,
    val displayName: String,
    val priority: Int = 0,
) {
    init {
        require(id.isNotBlank()) { "collector id must not be blank" }
        require(displayName.isNotBlank()) { "collector displayName must not be blank" }
    }
}

data class VirtualViewRect(
    val x: Double,
    val y: Double,
    val width: Double,
    val height: Double,
)

/**
 * 宿主 View 里一个不是 View 的元素（自绘内容、预渲染卡片里的图文……），由业务 [VirtualViewCollector] 报给 Facet，
 * 快照里成为宿主下的虚拟子节点（`virtual: true`）。
 *
 * 样式字段都可选，采集器直接读元素的属性填（不按像素估算），与原生 View 的同名字段同口径：颜色是 ARGB，
 * 尺寸是 dp。读不到就留 null，Facet 不会替它猜。
 */
data class VirtualViewNode(
    val id: String,
    val className: String,
    val frame: VirtualViewRect,
    val children: List<VirtualViewNode> = emptyList(),
    val text: String? = null,
    val accessibilityLabel: String? = null,
    val clickable: Boolean = false,
    val longClickable: Boolean = false,
    val enabled: Boolean = true,
    val selected: Boolean = false,
    val focused: Boolean = false,
    val scrollable: Boolean = false,
    val properties: Map<String, Any?> = emptyMap(),
    /** 元素是什么，取 [VirtualViewKind] 里的值；null 时按类名推断。 */
    val kind: String? = null,
    /** 文字颜色，ARGB。 */
    val textColor: Int? = null,
    /** 字号，dp。 */
    val textSize: Float? = null,
    /** 字重，100–900。 */
    val textWeight: Int? = null,
    /** 底色，ARGB。 */
    val backgroundColor: Int? = null,
    /** 圆角，dp；只在四角一致时填。 */
    val cornerRadius: Float? = null,
    /** 图片地址（[kind] 是 image 时）。 */
    val imageUrl: String? = null,
    /** 挂在这个元素上的关联数据（如设计 Token 绑定），格式与 ViewDataProvider 报给 View 的一样。 */
    val associatedData: List<com.facet.sdk.AssociatedDataCategory> = emptyList(),
)

/** [VirtualViewNode.kind] 的取值，与快照里 `kindData.kind` 一致。 */
object VirtualViewKind {
    const val TEXT = "text"
    const val IMAGE = "image"
    const val CONTROL = "control"
    const val INPUT = "input"
    const val CONTAINER = "container"

    internal val ALL = setOf(TEXT, IMAGE, CONTROL, INPUT, CONTAINER)
}

class VirtualViewCollectorContext(
    val density: Float,
) {
    private val safeDensity = density.takeIf { it.isFinite() && it > 0f } ?: 1f

    fun dpRect(
        leftPx: Number,
        topPx: Number,
        widthPx: Number,
        heightPx: Number,
    ): VirtualViewRect = VirtualViewRect(
        x = leftPx.toDouble() / safeDensity,
        y = topPx.toDouble() / safeDensity,
        width = widthPx.toDouble() / safeDensity,
        height = heightPx.toDouble() / safeDensity,
    )
}
