package com.facet.flutter

import android.view.View
import io.flutter.plugin.common.MethodChannel
import com.facet.sdk.ViewTreeCollector
import com.facet.sdk.transport.DisplayItem
import com.facet.sdk.transport.CreationLocation
import com.facet.sdk.transport.FlutterDebugInfo
import com.facet.sdk.transport.RectPayload
import com.facet.sdk.CollectorNodeIds
import io.flutter.embedding.engine.renderer.FlutterRenderer
import io.flutter.embedding.engine.renderer.RenderSurface
import java.lang.ref.WeakReference
import org.json.JSONObject
import org.json.JSONArray

class FlutterViewTreeCollector(private val channel: MethodChannel, private val renderer: FlutterRenderer) : ViewTreeCollector {
    override val source: String = "flutter"
    override val collectorId: String = "flutter-${java.util.UUID.randomUUID()}"
    private val ids = CollectorNodeIds()
    private var viewId: Long? = null
    @Volatile private var epoch: String? = null
    private var cachedScene: JSONObject? = null
    private var host: WeakReference<View>? = null
    private var cachedItems: List<DisplayItem> = emptyList()
    private var timedOut = false
    private var generation: Long = 0
    private val lock = Any()

    override fun canCollect(view: View): Boolean {
        return view is RenderSurface && view.attachedRenderer === renderer
    }
    override fun ownsNode(oid: Int): Boolean = ids.local(oid) != null

    override fun capabilities(): List<String> =
        listOf("tree", "detail", "screenshot", "hitTest", "highlight")

    override fun detail(oid: Int, callback: (Map<String, Any?>?) -> Unit) {
        val (localOid, engineEpoch) = ids.resolve(oid) ?: return callback(null)
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            channel.invokeMethod("detail", mapOf("oid" to localOid, "epoch" to engineEpoch), object : MethodChannel.Result {
                override fun success(result: Any?) {
                    @Suppress("UNCHECKED_CAST")
                    val detail = (result as? Map<String, Any?>)?.toMutableMap()
                    val container = host?.get()
                    val frame = detail?.get("frame") as? Map<*, *>
                    val coords = listOf("x", "y", "width", "height").map { (frame?.get(it) as? Number)?.toDouble() }
                    val mapping = synchronized(lock) { if (container != null) cachedScene?.let { hostMapping(container, it) } else null }
                    if (detail == null || ids.resolve(oid)?.second != engineEpoch || mapping?.optString("state") != "known" || coords.any { it == null || !it.isFinite() }) {
                        callback(null); return
                    }
                    val matrix = mapping.getJSONArray("value")
                    val scale = matrix.getDouble(0)
                    detail["frame"] = mapOf("x" to coords[0]!! * scale + matrix.getDouble(4), "y" to coords[1]!! * scale + matrix.getDouble(5),
                        "width" to coords[2]!! * scale, "height" to coords[3]!! * scale)
                    callback(detail)
                }
                override fun error(code: String, msg: String?, details: Any?) { callback(null) }
                override fun notImplemented() { callback(null) }
            })
        }
    }

    override fun screenshot(oid: Int, callback: (String?) -> Unit) {
        val (localOid, engineEpoch) = ids.resolve(oid) ?: return callback(null)
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            channel.invokeMethod("screenshot", mapOf("oid" to localOid, "epoch" to engineEpoch, "maxPixelRatio" to 2.0), object : MethodChannel.Result {
                override fun success(result: Any?) { callback(result as? String) }
                override fun error(code: String, msg: String?, details: Any?) { callback(null) }
                override fun notImplemented() { callback(null) }
            })
        }
    }

    override fun hitTest(x: Double, y: Double, callback: (Map<String, Any?>?) -> Unit) {
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            val container = host?.get()
            val id = viewId
            val engineEpoch = epoch
            if (container == null || id == null || engineEpoch == null || !canCollect(container)) { callback(null); return@post }
            val location = IntArray(2); container.getLocationOnScreen(location)
            val density = container.resources.displayMetrics.density.toDouble()
            channel.invokeMethod("hitTest", mapOf("x" to x - location[0] / density, "y" to y - location[1] / density, "viewId" to id, "epoch" to engineEpoch), object : MethodChannel.Result {
                override fun success(result: Any?) {
                    @Suppress("UNCHECKED_CAST")
                    val raw = result as? Map<String, Any?>
                    if (raw?.get("epoch") != epoch || epoch != engineEpoch) { callback(null); return }
                    val mapped = raw?.toMutableMap()
                    for (key in listOf("entries", "path")) {
                        val entries = raw?.get(key) as? List<*> ?: continue
                        mapped?.set(key, entries.filterIsInstance<Map<String, Any?>>().map { entry ->
                            val local = (entry["oid"] as? Number)?.toInt()
                            if (local == null) entry else entry + mapOf("oid" to ids.global(local, engineEpoch))
                        }.filter { key != "entries" || it["oid"] != null })
                    }
                    callback(mapped)
                }
                override fun error(code: String, msg: String?, details: Any?) { callback(null) }
                override fun notImplemented() { callback(null) }
            })
        }
    }

    override fun highlight(oid: Int, durationMs: Int, callback: (Boolean) -> Unit) {
        val (localOid, engineEpoch) = ids.resolve(oid) ?: return callback(false)
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            channel.invokeMethod("highlight", mapOf("oid" to localOid, "durationMs" to durationMs, "epoch" to engineEpoch), object : MethodChannel.Result {
                override fun success(result: Any?) { callback(result as? Boolean ?: false) }
                override fun error(code: String, msg: String?, details: Any?) { callback(false) }
                override fun notImplemented() { callback(false) }
            })
        }
    }

    override fun prefetch(onComplete: () -> Unit) {
        val currentGen: Long
        synchronized(lock) {
            timedOut = false
            cachedItems = emptyList()
            cachedScene = null
            viewId = null
            epoch = null
            generation++
            currentGen = generation
        }

        android.os.Handler(android.os.Looper.getMainLooper()).post {
            channel.invokeMethod("collectTree", null, object : MethodChannel.Result {
            override fun success(result: Any?) {
                synchronized(lock) {
                    if (currentGen == generation) {
                        val envelope = result as? Map<*, *>
                        val epoch = envelope?.get("epoch") as? String
                        val implicit = (envelope?.get("implicitViewId") as? Number)?.toLong()
                        val views = (envelope?.get("views") as? List<*>)?.filterIsInstance<Map<*, *>>() ?: emptyList()
                        val captured = views.singleOrNull { (it["viewId"] as? Number)?.toLong() == implicit }
                        if (epoch != null && implicit != null && captured != null) {
                            ids.beginEpoch(epoch)
                            val locals = mutableSetOf<Int>()
                            fun collectLocalIds(items: Any?) {
                                (items as? List<*>)?.filterIsInstance<Map<*, *>>()?.forEach { item ->
                                    (item["oid"] as? Number)?.toInt()?.let(locals::add)
                                    collectLocalIds(item["subitems"])
                                }
                            }
                            collectLocalIds(captured["items"]); ids.retain(locals)
                            cachedItems = parseDisplayItems(captured["items"])
                            val scene = captured["renderScene"] as? Map<*, *>
                            if (scene != null) {
                                val converted = JSONObject(scene)
                                val nodes = converted.optJSONArray("nodes")
                                if (nodes != null) for (i in 0 until nodes.length()) {
                                    val node = nodes.getJSONObject(i)
                                    val owners = node.optJSONArray("ownerOids") ?: JSONArray()
                                    val mapped = JSONArray()
                                    for (j in 0 until owners.length()) ids.global(owners.getInt(j))?.let { mapped.put("@android-flutter-$it") }
                                    node.remove("ownerOids"); node.put("ownerRuntimeIds", mapped)
                                }
                                cachedScene = converted
                            }
                            viewId = implicit
                            this@FlutterViewTreeCollector.epoch = epoch
                        }
                    }
                }
                onComplete()
            }

            override fun error(code: String, message: String?, details: Any?) {
                onComplete()
            }

            override fun notImplemented() {
                onComplete()
            }
        })
        }
    }

    override fun collectSubtree(container: View): List<DisplayItem> {
        synchronized(lock) {
            if (!canCollect(container)) return emptyList()
            host = WeakReference(container)
            if (timedOut) {
                return listOf(timeoutHintItem())
            }
            val items = cachedItems
            // Don't clear cache here — rely on generation increment in prefetch()
            // to invalidate stale data. This allows multiple FlutterViews or
            // retry scenarios to read the same cached result.
            return if (items.isEmpty()) items else sanitizeItems(items)
        }
    }

    /**
     * Defense-in-depth: recursively walk the tree and drop any DisplayItem whose
     * frame coordinates are not finite. Mirrors the iOS sanitizeItems logic.
     *
     * Android parseRect already guards via safeFloat (non-finite -> 0), so this
     * is an additional safety net rather than the primary guard.
     */
    private fun sanitizeItems(items: List<DisplayItem>): List<DisplayItem> {
        return items.mapNotNull { item ->
            val f = item.frame
            if (!isFiniteRect(f)) return@mapNotNull null

            val sanitizedSubs = sanitizeItems(item.subitems)
            if (sanitizedSubs.size == item.subitems.size) {
                item
            } else {
                item.copy(subitems = sanitizedSubs)
            }
        }
    }

    private fun isFiniteRect(r: RectPayload): Boolean {
        return r.x.isFinite() && r.y.isFinite() && r.width.isFinite() && r.height.isFinite()
    }

    override fun markTimedOut() {
        synchronized(lock) {
            timedOut = true
            cachedItems = emptyList()
            cachedScene = null
            generation++
        }
    }

    private fun parseDisplayItems(result: Any?): List<DisplayItem> {
        val list = result as? List<*> ?: return emptyList()
        return list.filterIsInstance<Map<*, *>>().mapNotNull { parseDisplayItem(it) }
    }

    @Suppress("UNCHECKED_CAST")
    private fun parseDisplayItem(json: Map<*, *>): DisplayItem? {
        val cls = json["cls"] as? String ?: return null
        val localOid = (json["oid"] as? Number)?.toInt() ?: return null
        val oid = ids.global(localOid) ?: return null
        val frameMap = json["frame"] as? Map<String, Any> ?: return null
        val boundsMap = json["bounds"] as? Map<String, Any> ?: return null

        val subitems = (json["subitems"] as? List<*>)
            ?.filterIsInstance<Map<*, *>>()
            ?.mapNotNull { parseDisplayItem(it) }
            ?: emptyList()

        return DisplayItem(
            cls = cls,
            oid = oid,
            frame = parseRect(frameMap),
            bounds = parseRect(boundsMap),
            alpha = safeFloat(json["alpha"], 1f),
            isHidden = json["isHidden"] as? Boolean ?: false,
            accessibilityIdentifier = json["accessibilityIdentifier"] as? String,
            accessibilityLabel = json["accessibilityLabel"] as? String,
            text = json["text"] as? String,
            // 314 §3.5 —— Dart 侧刻意「不写即未知」（element_collector.dart 只在成立时写
            // click/longClick/scrollable，只在 disabled 时写 enabled，selected 根本不发）。
            // 这里原本用 `?: false` / `?: true` 把三态补平，把 Dart 保住的语义又丢了一遍；
            // 其中 selected 更是凭空补出一个 Dart 从未上报过的 false。现在原样透传。
            click = json["click"] as? Boolean,
            longClick = json["longClick"] as? Boolean,
            enabled = json["enabled"] as? Boolean,
            selected = json["selected"] as? Boolean,
            focused = json["focused"] as? Boolean,
            focusable = json["focusable"] as? Boolean,
            editable = json["editable"] as? Boolean,
            value = json["value"] as? String,
            placeholder = json["placeholder"] as? String,
            scrollable = json["scrollable"] as? Boolean,
            scrollDirection = json["scrollDirection"] as? String,
            backgroundColor = json["backgroundColor"] as? String,
            cornerRadius = safeOptFloat(json["cornerRadius"]),
            textColor = json["textColor"] as? String,
            textSize = safeOptFloat(json["textSize"]),
            textFont = json["textFont"] as? String,
            textWeight = (json["textWeight"] as? Number)?.toInt(),
            textMaxLines = (json["textMaxLines"] as? Number)?.toInt(),
            textAlignment = json["textAlignment"] as? String,
            lineHeight = safeOptFloat(json["lineHeight"]),
            lineSpacing = safeOptFloat(json["lineSpacing"]),
            lineCount = (json["lineCount"] as? Number)?.toInt(),
            truncated = json["truncated"] as? Boolean,
            textInnerBoundsX = safeOptFloat(json["textInnerBoundsX"]),
            textInnerBoundsY = safeOptFloat(json["textInnerBoundsY"]),
            textInnerBoundsW = safeOptFloat(json["textInnerBoundsW"]),
            textInnerBoundsH = safeOptFloat(json["textInnerBoundsH"]),
            clipsToBounds = json["clipsToBounds"] as? Boolean,
            scrollOffsetX = safeOptFloat(json["scrollOffsetX"]),
            scrollOffsetY = safeOptFloat(json["scrollOffsetY"]),
            contentWidth = safeOptFloat(json["contentWidth"]),
            contentHeight = safeOptFloat(json["contentHeight"]),
            contentInsetTop = safeOptFloat(json["contentInsetTop"]),
            contentInsetLeft = safeOptFloat(json["contentInsetLeft"]),
            contentInsetBottom = safeOptFloat(json["contentInsetBottom"]),
            contentInsetRight = safeOptFloat(json["contentInsetRight"]),
            safeAreaTop = null, safeAreaLeft = null, safeAreaBottom = null, safeAreaRight = null,
            elevation = safeOptFloat(json["elevation"]),
            rotation = safeOptFloat(json["rotation"]),
            scaleX = safeOptFloat(json["scaleX"]),
            scaleY = safeOptFloat(json["scaleY"]),
            borderWidth = safeOptFloat(json["borderWidth"]),
            borderColor = json["borderColor"] as? String,
            classChain = (json["classChain"] as? List<*>)?.filterIsInstance<String>(),
            hostViewController = null,
            source = json["source"] as? String,
            virtual = json["virtual"] as? Boolean,
            flutterDebug = parseFlutterDebug(json["flutterDebug"], json),
            subitems = subitems,
        )
    }

    @Suppress("UNCHECKED_CAST")
    private fun parseFlutterDebug(value: Any?, topLevel: Map<*, *>): FlutterDebugInfo? {
        val map = value as? Map<String, Any?> ?: return null
        val locMap = topLevel["creationLocation"] as? Map<String, Any?>
        val creationLoc = if (locMap != null) {
            val file = locMap["file"] as? String
            val line = (locMap["line"] as? Number)?.toInt()
            val column = (locMap["column"] as? Number)?.toInt()
            if (file != null && line != null && column != null) {
                CreationLocation(file = file, line = line, column = column, name = locMap["name"] as? String)
            } else null
        } else null
        return FlutterDebugInfo(
            widgetType = map["widgetType"] as? String,
            widgetKey = map["widgetKey"] as? String,
            renderObjectType = map["renderObjectType"] as? String,
            constraints = map["constraints"] as? String,
            constraintsTight = map["constraintsTight"] as? Boolean,
            constraintsUnbounded = map["constraintsUnbounded"] as? Boolean,
            flexFactor = (map["flexFactor"] as? Number)?.toInt(),
            flexFit = map["flexFit"] as? String,
            hasOverflow = map["hasOverflow"] as? Boolean,
            overflowAmount = safeOptFloat(map["overflowAmount"]),
            isRepaintBoundary = map["isRepaintBoundary"] as? Boolean,
            hasKey = map["hasKey"] as? Boolean,
            keyType = map["keyType"] as? String,
            semanticsId = (map["semanticsId"] as? Number)?.toInt(),
            creationLocation = creationLoc,
            isLocalProject = topLevel["isLocalProject"] as? Boolean,
        )
    }

    private fun safeFloat(value: Any?, fallback: Float = 0f): Float {
        val f = (value as? Number)?.toFloat() ?: return fallback
        return if (f.isFinite()) f else fallback
    }

    private fun safeOptFloat(value: Any?): Float? {
        val f = (value as? Number)?.toFloat() ?: return null
        return if (f.isFinite()) f else null
    }

    private fun parseRect(map: Map<String, Any>): RectPayload {
        return RectPayload(
            x = safeFloat(map["x"]).toDouble(),
            y = safeFloat(map["y"]).toDouble(),
            width = safeFloat(map["width"]).toDouble(),
            height = safeFloat(map["height"]).toDouble(),
        )
    }

    override fun renderEvidence(container: View): JSONObject? = synchronized(lock) {
        val scene = cachedScene ?: return@synchronized null
        val value = JSONObject(scene.toString())
        value.put("localToScreen", hostMapping(container, scene))
        JSONObject().put("state", "known").put("value", value)
    }

    private fun hostMapping(container: View, scene: JSONObject): JSONObject {
        val density = container.resources.displayMetrics.density.toDouble()
        val viewport = scene.optJSONObject("viewport")
        var valid = canCollect(container) && container.isAttachedToWindow && container.windowVisibility == View.VISIBLE && viewport != null && density > 0 &&
            kotlin.math.abs(scene.optDouble("devicePixelRatio") - density) < 0.0001 &&
            kotlin.math.abs(viewport!!.optDouble("w") * density - container.width) <= 1 &&
            kotlin.math.abs(viewport.optDouble("h") * density - container.height) <= 1
        var ancestor: View? = container
        while (ancestor != null) {
            val matrix = FloatArray(9); ancestor.matrix.getValues(matrix)
            valid = valid && !ancestor.isLayoutRequested && !ancestor.hasTransientState() && ancestor.animation == null &&
                kotlin.math.abs(matrix[0] - 1) < 0.000001 && kotlin.math.abs(matrix[4] - 1) < 0.000001 &&
                kotlin.math.abs(matrix[8] - 1) < 0.000001 &&
                listOf(1, 3, 6, 7).all { kotlin.math.abs(matrix[it]) < 0.000001 } &&
                kotlin.math.abs(matrix[2] - kotlin.math.round(matrix[2])) < 0.000001 &&
                kotlin.math.abs(matrix[5] - kotlin.math.round(matrix[5])) < 0.000001
            ancestor = ancestor.parent as? View
        }
        val location = IntArray(2); container.getLocationOnScreen(location)
        return if (valid) JSONObject().put("state", "known").put("value", JSONArray(listOf(density, 0, 0, density, location[0], location[1])))
            else JSONObject().put("state", "unknown").put("reason", "flutter-host-mapping-unvalidated")
    }

    override fun dispose() = synchronized(lock) {
        generation++; cachedItems = emptyList(); cachedScene = null; viewId = null; epoch = null; host?.clear(); ids.clear()
    }

    private fun timeoutHintItem(): DisplayItem {
        return DisplayItem(
            cls = "Flutter", oid = 0,
            frame = RectPayload(0.0, 0.0, 0.0, 0.0),
            bounds = RectPayload(0.0, 0.0, 0.0, 0.0),
            alpha = 1f, isHidden = false,
            accessibilityIdentifier = null, accessibilityLabel = null,
            text = "[Flutter] Collection timed out (3s). Retry or check for deadlocks.",
            click = false, longClick = false, enabled = true, selected = false, focused = null,
            scrollable = false, scrollDirection = null,
            backgroundColor = null, cornerRadius = null,
            textColor = null, textSize = null, textFont = null, textWeight = null,
            textMaxLines = null, textAlignment = null,
            lineHeight = null, lineSpacing = null, lineCount = null, truncated = null,
            textInnerBoundsX = null, textInnerBoundsY = null,
            textInnerBoundsW = null, textInnerBoundsH = null,
            clipsToBounds = null,
            scrollOffsetX = null, scrollOffsetY = null,
            contentWidth = null, contentHeight = null,
            contentInsetTop = null, contentInsetLeft = null,
            contentInsetBottom = null, contentInsetRight = null,
            safeAreaTop = null, safeAreaLeft = null, safeAreaBottom = null, safeAreaRight = null,
            elevation = null, rotation = null, scaleX = null, scaleY = null,
            borderWidth = null, borderColor = null,
            classChain = null, hostViewController = null,
            source = "flutter", virtual = true,
            subitems = emptyList(),
        )
    }
}
