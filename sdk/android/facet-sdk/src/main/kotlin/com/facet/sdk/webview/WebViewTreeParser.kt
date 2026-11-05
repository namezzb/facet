package com.facet.sdk.webview

import com.facet.sdk.transport.DisplayItem
import com.facet.sdk.transport.RectPayload
import org.json.JSONObject

/**
 * Pure JSON -> [DisplayItem] conversion for the WebView DOM walk, plus the kernel-independent
 * walk script. Kept free of Android framework types so it is unit-testable on the plain JVM.
 */
internal object WebViewTreeParser {

    /** Reserved high oid range for virtual DOM nodes; disambiguation is by `source` at routing. */
    const val OID_BASE = 0x7A00_0000

    const val SOURCE = "webview"

    /**
     * Convert the walk result to a collector subtree. DOM rects are CSS px, viewport-relative.
     * The core stitch (WebSocketServer.scaleCollectorItem) later does
     * `x = frame.x * density + webViewScreenOffsetPx`. An element's device-px offset within the
     * WebView is `cssX * devicePixelRatio`, so we output `frame = cssRect * (dpr / density)`;
     * after ×density the stitch yields `cssRect * dpr` = correct device px, in every viewport
     * configuration (incl. fixed-width mobile pages where dpr != density). `bounds` is not scaled
     * by the stitch, so it is emitted directly in device px (`cssRect * dpr`) to match frame size.
     *
     * @return one root DisplayItem wrapped in a list, empty list if the page had no root,
     *         or null if the JSON was absent/unparseable.
     */
    fun parse(json: String?, density: Float, oidOffset: Int = 0): List<DisplayItem>? {
        if (json.isNullOrBlank() || json == "null") return null
        return try {
            val obj = JSONObject(json)
            val dpr = obj.optDouble("dpr", 1.0)
            val root = obj.optJSONObject("root") ?: return emptyList()
            val k = if (density > 0f) dpr / density else dpr
            listOf(withWalkDiagnostics(parseNode(root, k, dpr, oidOffset), obj))
        } catch (t: Throwable) {
            null
        }
    }

    /** devicePixelRatio reported by the walk result, or null if absent/unparseable. */
    fun parseDpr(json: String?): Double? {
        if (json.isNullOrBlank() || json == "null") return null
        return try {
            JSONObject(json).optDouble("dpr", 1.0)
        } catch (t: Throwable) {
            null
        }
    }

    private fun parseNode(node: JSONObject, k: Double, dpr: Double, oidOffset: Int): DisplayItem {
        val id = node.optInt("id", 0)
        val tag = node.optString("tag", "node")
        val x = node.optDouble("x", 0.0)
        val y = node.optDouble("y", 0.0)
        val w = node.optDouble("w", 0.0)
        val h = node.optDouble("h", 0.0)

        val childrenJson = node.optJSONArray("children")
        val children = ArrayList<DisplayItem>(childrenJson?.length() ?: 0)
        if (childrenJson != null) {
            for (i in 0 until childrenJson.length()) {
                childrenJson.optJSONObject(i)?.let { children.add(parseNode(it, k, dpr, oidOffset)) }
            }
        }

        val cssCls = node.optStringOrNull("cls")
        val scrollable = node.optBoolean("scrollable", false)
        val sx = if (node.has("sx") && !node.isNull("sx")) node.optDouble("sx", 0.0) else null
        val sy = if (node.has("sy") && !node.isNull("sy")) node.optDouble("sy", 0.0) else null
        val cw = if (node.has("cw") && !node.isNull("cw")) node.optDouble("cw", 0.0) else null
        val ch = if (node.has("ch") && !node.isNull("ch")) node.optDouble("ch", 0.0) else null
        val alpha = node.optFloatOrNull("op") ?: 1f
        val backgroundColor = node.optStringOrNull("bg")
        val cornerRadius = node.optFloatOrNull("rad")
        val borderWidth = node.optFloatOrNull("bw")
        val borderColor = node.optStringOrNull("bc")
        val clipsToBounds = if (node.optBoolean("clip", false)) true else null
        val rotation = node.optFloatOrNull("rot")
        val scaleX = node.optFloatOrNull("kx")
        val scaleY = node.optFloatOrNull("ky")
        // 314 §3.5 —— walk.js 对 `en` 只在 disabled 时发、`sel` 只在成立时发，也就是说
        // 「键缺席」本身就是它要表达的东西。此前这里补成 true / false，等于把 DOM 侧
        // 「没这回事」翻译成「明确观测到的否」；鸿蒙的 ArkWebCollector 又选择省略，
        // 于是同一份 walk.js 在两端产出不同的 ViewState。统一为原样透传。
        val enabled = node.optBooleanOrNull("en")
        val selected = node.optBooleanOrNull("sel")
        val focused = node.optBooleanOrNull("foc")
        val textColor = node.optStringOrNull("col")
        val textSize = node.optFloatOrNull("fs")
        val textFont = node.optStringOrNull("ff")
        val textWeight = node.optIntOrNull("fw")
        val textAlignment = node.optStringOrNull("ta")
        val lineHeight = node.optFloatOrNull("lh")
        val lineSpacing = node.optFloatOrNull("lsp")
        val lineCount = node.optIntOrNull("lc")
        val maxLines = node.optIntOrNull("ml")
        val truncated = node.optBooleanOrNull("tr")
        val textInnerBoundsX = node.optDoubleOrNull("tx")?.times(k)?.toFloat()
        val textInnerBoundsY = node.optDoubleOrNull("ty")?.times(k)?.toFloat()
        val textInnerBoundsW = node.optDoubleOrNull("tw")?.times(k)?.toFloat()
        val textInnerBoundsH = node.optDoubleOrNull("th")?.times(k)?.toFloat()
        // walk.js 只在元素挂了 `oncontextmenu` 时才发 `lclick`，缺席是常态而非「明确不可长按」。
        val longClick = node.optBooleanOrNull("lclick")
        val webviewDebug = buildMap<String, String> {
            put("tag", tag)
            node.optStringOrNull("domId")?.let { put("domId", it) }
            cssCls?.let { put("cssClass", it) }
            node.optStringOrNull("role")?.let { put("role", it) }
            node.optStringOrNull("aria")?.let { put("ariaLabel", it) }
            node.optStringOrNull("href")?.let { put("href", it) }
            node.optStringOrNull("itype")?.let { put("inputType", it) }
            node.optStringOrNull("src")?.let { put("src", it) }
            node.optStringOrNull("isz")?.let { put("imgSize", it) }
            node.optStringOrNull("zi")?.let { put("zIndex", it) }
            node.optStringOrNull("bgi")?.let { put("bgImage", it) }
            node.optStringOrNull("ph")?.let { put("placeholder", it) }
            WEBVIEW_DEBUG_FIELDS.forEach { (rawKey, debugKey) ->
                node.optStringOrNull(rawKey)?.let { put(debugKey, it) }
            }
        }
        return DisplayItem(
            cls = tag,
            oid = OID_BASE + oidOffset + id,
            frame = RectPayload(x = x * k, y = y * k, width = w * k, height = h * k),
            bounds = RectPayload(x = 0.0, y = 0.0, width = w * dpr, height = h * dpr),
            alpha = alpha,
            isHidden = node.optString("visibility") in listOf("hidden", "collapse"),
            visibilityScope = "self",
            accessibilityIdentifier = node.optStringOrNull("domId"),
            accessibilityLabel = node.optStringOrNull("aria"),
            text = node.optStringOrNull("text"),
            click = node.optBoolean("clickable", false),
            longClick = longClick,
            enabled = enabled,
            selected = selected,
            focused = focused,
            focusable = node.optBooleanOrNull("focusable"),
            editable = node.optBooleanOrNull("editable"),
            scrollable = scrollable,
            scrollDirection = node.optStringOrNull("sd"),
            backgroundColor = backgroundColor,
            cornerRadius = cornerRadius,
            textColor = textColor,
            textSize = textSize,
            textFont = textFont,
            textWeight = textWeight,
            textMaxLines = maxLines,
            textAlignment = textAlignment,
            lineHeight = lineHeight,
            lineSpacing = lineSpacing,
            lineCount = lineCount,
            truncated = truncated,
            textInnerBoundsX = textInnerBoundsX,
            textInnerBoundsY = textInnerBoundsY,
            textInnerBoundsW = textInnerBoundsW,
            textInnerBoundsH = textInnerBoundsH,
            clipsToBounds = clipsToBounds,
            scrollOffsetX = sx?.let { (it * k).toFloat() },
            scrollOffsetY = sy?.let { (it * k).toFloat() },
            contentWidth = cw?.let { (it * k).toFloat() },
            contentHeight = ch?.let { (it * k).toFloat() },
            contentInsetTop = null,
            contentInsetLeft = null,
            contentInsetBottom = null,
            contentInsetRight = null,
            safeAreaTop = null,
            safeAreaLeft = null,
            safeAreaBottom = null,
            safeAreaRight = null,
            elevation = null,
            rotation = rotation,
            scaleX = scaleX,
            scaleY = scaleY,
            borderWidth = borderWidth,
            borderColor = borderColor,
            classChain = cssCls?.split(' ')?.filter { it.isNotBlank() }?.takeIf { it.isNotEmpty() },
            hostViewController = null,
            source = SOURCE,
            virtual = true,
            webviewDebug = webviewDebug,
            subitems = children,
        )
    }

    fun timeoutHintItem(): DisplayItem = DisplayItem(
        cls = "WebView", oid = OID_BASE,
        frame = RectPayload(0.0, 0.0, 0.0, 0.0),
        bounds = RectPayload(0.0, 0.0, 0.0, 0.0),
        alpha = 1f, isHidden = false,
        accessibilityIdentifier = null, accessibilityLabel = null,
        text = "[WebView] DOM collection timed out. Retry or check JS is enabled.",
        // 采集超时的占位节点：什么都没观测到，状态一律未采集（314 §3.1）。
        click = null, longClick = null, enabled = null, selected = null, focused = null,
        scrollable = null, scrollDirection = null,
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
        source = SOURCE, virtual = true,
        subitems = emptyList(),
    )

    private fun JSONObject.optStringOrNull(key: String): String? {
        if (isNull(key)) return null
        val v = optString(key, "")
        return v.ifBlank { null }
    }

    private fun JSONObject.optFloatOrNull(key: String): Float? {
        if (!has(key) || isNull(key)) return null
        val v = optDouble(key, Double.NaN)
        return if (v.isNaN()) null else v.toFloat()
    }

    private fun JSONObject.optDoubleOrNull(key: String): Double? {
        if (!has(key) || isNull(key)) return null
        val v = optDouble(key, Double.NaN)
        return v.takeIf { it.isFinite() }
    }

    private fun JSONObject.optIntOrNull(key: String): Int? {
        if (!has(key) || isNull(key)) return null
        return optInt(key)
    }

    private fun JSONObject.optBooleanOrNull(key: String): Boolean? {
        return opt(key) as? Boolean
    }

    private fun withWalkDiagnostics(root: DisplayItem, result: JSONObject): DisplayItem {
        val document = result.optJSONObject("doc")
        val debug = (root.webviewDebug ?: emptyMap()).toMutableMap()
        debug["captureNodeCount"] = result.optInt("count", 0).toString()
        debug["captureTruncated"] = result.optBoolean("truncated", false).toString()
        result.optDoubleOrNull("ms")?.let { debug["captureDurationMs"] = formatNumber(it) }
        document?.optStringOrNull("url")?.let { debug["documentUrl"] = it }
        document?.optStringOrNull("title")?.let { debug["documentTitle"] = it }
        document?.optStringOrNull("lang")?.let { debug["documentLang"] = it }
        document?.optStringOrNull("ready")?.let { debug["documentReadyState"] = it }
        document?.optStringOrNull("viewport")?.let { debug["viewport"] = it }
        return root.copy(webviewDebug = debug)
    }

    private fun formatNumber(value: Double): String =
        if (value % 1.0 == 0.0) value.toInt().toString() else "%.2f".format(java.util.Locale.ROOT, value)

    /** DOM/CSS-only evidence. Values are bounded strings so the public ViewNode schema stays unchanged. */
    private val WEBVIEW_DEBUG_FIELDS = listOf(
        "geometrySource" to "geometrySource", "tid" to "testId", "path" to "domPath", "ir" to "interactiveReasons",
        "ad" to "ariaDescription", "aD" to "ariaDisabled", "ae" to "ariaExpanded",
        "ac" to "ariaChecked", "aS" to "ariaSelected", "nm" to "name",
        "target" to "target", "auto" to "autocomplete", "im" to "inputMode",
        "ce" to "contentEditable", "val" to "value", "vs" to "valueState",
        "disp" to "display", "pos" to "position", "ov" to "overflow",
        "pe" to "pointerEvents", "box" to "boxModel", "rads" to "borderRadii",
        "sh" to "boxShadow", "ol" to "outline", "fil" to "filter",
        "bfil" to "backdropFilter", "tor" to "transformOrigin", "ws" to "whiteSpace",
        "ls" to "letterSpacing", "td" to "textDecoration", "to" to "textOverflow",
        "ofit" to "objectFit", "opos" to "objectPosition", "alt" to "alt",
        "pb" to "pseudoBefore", "pa" to "pseudoAfter", "stack" to "stackingContext",
        "shadow" to "openShadowRoot", "fsrc" to "frameSrc", "faccess" to "frameAccess",
    )

    /**
     * Kernel-independent DOM walker. Returns a plain object (single-encoded JSON via the kernel's
     * evaluateJavascript). Web-standard APIs only, so it runs identically on system WebView,
     * UC/U4, X5 and Crosswalk. Bounded (MAX_NODES/DEPTH) because it runs on the UI thread. Rects
     * are CSS px, viewport-relative; `dpr` lets native convert to device px.
     */
    val WALK_JS: String = FacetDomScripts.walk

    /**
     * Resolves a node from the per-walk registry and returns its live attributes + computed
     * style + truncated outerHTML. Rects are CSS px. Kept in sync with the iOS copy in
     * WebViewTreeCollector.detailJS.
     */
    fun detailJs(jsId: Int): String = """
(function(){
  var CW = window.__cw || {};
  var el = CW.reg ? CW.reg[$jsId] : null;
  if(!el || !el.getBoundingClientRect){ return null; }
  var r = CW.frameOf ? CW.frameOf(el) : null; if(!r)return null;
  var cs = null;
  try { cs = el.ownerDocument.defaultView.getComputedStyle(el); } catch(e){}
  var t='';
  for(var n=el.firstChild;n;n=n.nextSibling){ if(n.nodeType===3){ t+=n.nodeValue; } }
  t=t.replace(/\s+/g,' ').replace(/^ | ${'$'}/g,'');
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
""".trimIndent()

    /**
     * elementFromPoint at CSS-px coordinates, then walks up the ancestor chain emitting every
     * element known to the current walk registry (innermost first). Kept in sync with the iOS
     * copy in WebViewTreeCollector.hitTestJS.
     */
    fun hitTestJs(cssX: Double, cssY: Double): String = FacetDomScripts.hitTest
        .replace("__FACET_X__", cssX.toString()).replace("__FACET_Y__", cssY.toString())

    /** Draws a fixed-position overlay over the node's current rect for the given duration. */
    fun highlightJs(jsId: Int, durationMs: Int): String {
        val duration = durationMs.coerceIn(50, 5000)
        return """
(function(){
  var CW = window.__cw || {};
  var el = CW.reg ? CW.reg[$jsId] : null;
  if(!el || !el.getBoundingClientRect){ return false; }
  var r = CW.frameOf ? CW.frameOf(el) : null; if(!r)return null;
  var ov = document.createElement('div');ov.setAttribute('data-facet-highlight','true');
  ov.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;box-sizing:border-box;'
    + 'border:2px solid #ff3b30;background:rgba(255,59,48,.18);'
    + 'left:' + r.left + 'px;top:' + r.top + 'px;width:' + r.width + 'px;height:' + r.height + 'px;';
  document.documentElement.appendChild(ov);
  setTimeout(function(){ if(ov.parentNode){ ov.parentNode.removeChild(ov); } }, $duration);
  return true;
})();
""".trimIndent()
    }
}
