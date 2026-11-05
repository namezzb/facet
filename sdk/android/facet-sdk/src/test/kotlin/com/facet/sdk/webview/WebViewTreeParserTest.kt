package com.facet.sdk.webview

import org.json.JSONObject
import com.facet.sdk.transport.MessageCodec
import org.junit.Assert.assertFalse
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WebViewTreeParserTest {

    private fun walkJson(
        dpr: Double,
        root: JSONObject,
        truncated: Boolean = false,
    ): String = JSONObject()
        .put("dpr", dpr)
        .put("count", 1)
        .put("truncated", truncated)
        .put("root", root)
        .toString()

    private fun node(
        id: Int,
        tag: String,
        x: Double, y: Double, w: Double, h: Double,
        children: List<JSONObject> = emptyList(),
        extra: JSONObject.() -> Unit = {},
    ): JSONObject = JSONObject().apply {
        put("id", id); put("tag", tag)
        put("x", x); put("y", y); put("w", w); put("h", h)
        put("children", children.fold(org.json.JSONArray()) { a, c -> a.put(c) })
        extra()
    }

    @Test fun `CSS hidden parent retains visible child and self-only scope`() {
        val child = node(2, "button", 10.0, 10.0, 30.0, 20.0, extra = { put("visibility", "visible") })
        val parent = node(1, "section", 0.0, 0.0, 100.0, 100.0, children = listOf(child), extra = { put("visibility", "hidden") })
        val parsed = WebViewTreeParser.parse(walkJson(1.0, parent), 1f)!!.single()
        assertTrue(parsed.isHidden)
        assertEquals("self", parsed.visibilityScope)
        assertFalse(parsed.subitems.single().isHidden)
    }

    @Test
    fun `dpr equals density collapses scale factor to 1`() {
        // Common case: <meta viewport width=device-width>, so devicePixelRatio == density.
        val json = walkJson(dpr = 3.0, root = node(1, "div", x = 10.0, y = 20.0, w = 100.0, h = 50.0))
        val items = WebViewTreeParser.parse(json, density = 3.0f)!!
        val root = items.single()
        // frame goes through the stitch's ×density; with k = dpr/density = 1 it stays CSS px.
        assertEquals(10.0, root.frame.x, 1e-6)
        assertEquals(20.0, root.frame.y, 1e-6)
        assertEquals(100.0, root.frame.width, 1e-6)
        assertEquals(50.0, root.frame.height, 1e-6)
        // bounds are emitted directly in device px (css * dpr).
        assertEquals(300.0, root.bounds.width, 1e-6)
        assertEquals(150.0, root.bounds.height, 1e-6)
    }

    @Test
    fun `fixed-width viewport where dpr differs from density still lands at correct device px`() {
        // Fixed 750px mobile page: dpr != density. The invariant that must hold is
        // frame * density (what the stitch applies) == css * dpr (true device-px offset).
        val dpr = 2.0
        val density = 3.0f
        val json = walkJson(dpr = dpr, root = node(1, "span", x = 30.0, y = 60.0, w = 90.0, h = 15.0))
        val root = WebViewTreeParser.parse(json, density)!!.single()

        val k = dpr / density // 2/3
        assertEquals(30.0 * k, root.frame.x, 1e-6)
        assertEquals(60.0 * k, root.frame.y, 1e-6)

        // Post-stitch invariant.
        assertEquals(30.0 * dpr, root.frame.x * density, 1e-6)
        assertEquals(60.0 * dpr, root.frame.y * density, 1e-6)
        assertEquals(90.0 * dpr, root.frame.width * density, 1e-6)
    }

    @Test
    fun `node metadata and oid namespacing are carried through`() {
        val root = node(7, "a", x = 0.0, y = 0.0, w = 10.0, h = 10.0) {
            put("domId", "cta")
            put("cls", "btn primary")
            put("aria", "Buy now")
            put("text", "Buy")
            put("clickable", true)
            put("scrollable", false)
            put("sd", JSONObject.NULL)
        }
        val item = WebViewTreeParser.parse(walkJson(1.0, root), density = 1.0f)!!.single()
        assertEquals("a", item.cls)
        assertEquals(WebViewTreeParser.OID_BASE + 7, item.oid)
        assertEquals("webview", item.source)
        assertEquals(true, item.virtual)
        assertEquals("cta", item.accessibilityIdentifier)
        assertEquals("Buy now", item.accessibilityLabel)
        assertEquals("Buy", item.text)
        assertEquals(true, item.click)
        assertEquals(listOf("btn", "primary"), item.classChain)
    }

    @Test
    fun `webviewDebug carries DOM-specific attributes`() {
        val root = node(3, "a", x = 0.0, y = 0.0, w = 10.0, h = 10.0) {
            put("domId", "more-link")
            put("cls", "link--x1y2z3")
            put("role", "link")
            put("aria", "更多")
            put("href", "https://facet.local/more")
        }
        val item = WebViewTreeParser.parse(walkJson(1.0, root), density = 1.0f)!!.single()
        val debug = item.webviewDebug!!
        assertEquals("a", debug["tag"])
        assertEquals("more-link", debug["domId"])
        assertEquals("link--x1y2z3", debug["cssClass"])
        assertEquals("link", debug["role"])
        assertEquals("更多", debug["ariaLabel"])
        assertEquals("https://facet.local/more", debug["href"])
        assertNull(debug["inputType"])
    }

    @Test
    fun `input type is exposed via webviewDebug`() {
        val root = node(4, "input", x = 0.0, y = 0.0, w = 10.0, h = 10.0) {
            put("itype", "text")
        }
        val item = WebViewTreeParser.parse(walkJson(1.0, root), density = 1.0f)!!.single()
        assertEquals("text", item.webviewDebug!!["inputType"])
    }

    @Test
    fun `scroll offsets and content size are scaled like frame`() {
        // Same unit invariant as frame: emitted value * density == css * dpr.
        val dpr = 2.0
        val density = 4.0f
        val root = node(5, "div", x = 0.0, y = 0.0, w = 100.0, h = 50.0) {
            put("scrollable", true)
            put("sd", "vertical")
            put("sx", 0.0)
            put("sy", 120.0)
            put("cw", 100.0)
            put("ch", 900.0)
        }
        val item = WebViewTreeParser.parse(walkJson(dpr, root), density)!!.single()
        val k = (dpr / density).toFloat()
        assertEquals(0.0f, item.scrollOffsetX!!, 1e-4f)
        assertEquals(120.0f * k, item.scrollOffsetY!!, 1e-4f)
        assertEquals(100.0f * k, item.contentWidth!!, 1e-4f)
        assertEquals(900.0f * k, item.contentHeight!!, 1e-4f)
    }

    @Test
    fun `non-scrollable node leaves scroll fields null`() {
        val root = node(6, "p", x = 0.0, y = 0.0, w = 10.0, h = 10.0)
        val item = WebViewTreeParser.parse(walkJson(1.0, root), density = 1.0f)!!.single()
        assertNull(item.scrollOffsetX)
        assertNull(item.scrollOffsetY)
        assertNull(item.contentWidth)
        assertNull(item.contentHeight)
    }

    @Test
    fun `children are parsed recursively`() {
        val child1 = node(2, "li", x = 0.0, y = 0.0, w = 5.0, h = 5.0)
        val child2 = node(3, "li", x = 0.0, y = 5.0, w = 5.0, h = 5.0)
        val root = node(1, "ul", x = 0.0, y = 0.0, w = 5.0, h = 10.0, children = listOf(child1, child2))
        val item = WebViewTreeParser.parse(walkJson(1.0, root), density = 1.0f)!!.single()
        assertEquals(2, item.subitems.size)
        assertEquals(WebViewTreeParser.OID_BASE + 2, item.subitems[0].oid)
        assertEquals("li", item.subitems[1].cls)
    }

    @Test
    fun `blank or null json yields null, empty root yields empty list`() {
        assertNull(WebViewTreeParser.parse(null, 2.0f))
        assertNull(WebViewTreeParser.parse("", 2.0f))
        assertNull(WebViewTreeParser.parse("null", 2.0f))
        val noRoot = JSONObject().put("dpr", 2.0).put("count", 0).toString()
        assertEquals(emptyList<Any>(), WebViewTreeParser.parse(noRoot, 2.0f))
    }

    @Test
    fun `computed style and text fields fill DisplayItem`() {
        val root = node(1, "button", x = 0.0, y = 0.0, w = 80.0, h = 30.0) {
            put("op", 0.9)
            put("bg", "rgb(255, 210, 30)")
            put("rad", 14.0)
            put("bw", 1.0)
            put("bc", "rgb(255, 255, 255)")
            put("clip", true)
            put("rot", -6.0)
            put("kx", 1.5)
            put("ky", 2.0)
            put("col", "rgb(92, 58, 0)")
            put("fs", 13.0)
            put("ff", "sans-serif")
            put("fw", 700)
            put("ta", "center")
            put("lh", 18.0)
        }
        val item = WebViewTreeParser.parse(walkJson(1.0, root), density = 1.0f)!!.single()
        assertEquals(0.9f, item.alpha, 1e-4f)
        assertEquals("rgb(255, 210, 30)", item.backgroundColor)
        assertEquals(14.0f, item.cornerRadius!!, 1e-4f)
        assertEquals(1.0f, item.borderWidth!!, 1e-4f)
        assertEquals("rgb(255, 255, 255)", item.borderColor)
        assertEquals(true, item.clipsToBounds)
        assertEquals(-6.0f, item.rotation!!, 1e-4f)
        assertEquals(1.5f, item.scaleX!!, 1e-4f)
        assertEquals(2.0f, item.scaleY!!, 1e-4f)
        assertEquals("rgb(92, 58, 0)", item.textColor)
        assertEquals(13.0f, item.textSize!!, 1e-4f)
        assertEquals("sans-serif", item.textFont)
        assertEquals(700, item.textWeight)
        assertEquals("center", item.textAlignment)
        assertEquals(18.0f, item.lineHeight!!, 1e-4f)
    }

    @Test
    fun `element state fields map to enabled selected focused`() {
        val root = node(1, "input", x = 0.0, y = 0.0, w = 10.0, h = 10.0) {
            put("en", false)
            put("sel", true)
            put("foc", true)
            put("lclick", true)
        }
        val item = WebViewTreeParser.parse(walkJson(1.0, root), density = 1.0f)!!.single()
        assertEquals(false, item.enabled)
        assertEquals(true, item.selected)
        assertEquals(true, item.focused)
        assertEquals(true, item.longClick)
    }

    @Test
    fun `absent state keys stay unknown while style still falls back`() {
        val root = node(1, "div", x = 0.0, y = 0.0, w = 10.0, h = 10.0)
        val item = WebViewTreeParser.parse(walkJson(1.0, root), density = 1.0f)!!.single()
        assertEquals(1.0f, item.alpha, 1e-4f)
        // planning/314 §3.5 —— 这几条此前断言的是 enabled=true / selected=false，即「缺键补默认值」。
        // walk.js 对 `en` 只在 disabled 时发、`sel` 只在成立时发，键缺席**就是**它要表达的
        // 「没这回事」；补成明确的 true/false 等于把 DOM 的沉默翻译成观测结论。鸿蒙的
        // ArkWebCollector 对同一份 walk.js 又选择省略，于是同一个网页在两端的 ViewState 不同。
        // 这是有意的契约变更，不是把旧断言改绿。
        assertNull(item.enabled)
        assertNull(item.selected)
        assertNull(item.focused)
        assertNull(item.longClick)
        assertNull(item.backgroundColor)
        assertNull(item.cornerRadius)
        assertNull(item.clipsToBounds)
        assertNull(item.rotation)
        assertNull(item.textColor)
        assertNull(item.textSize)
    }

    @Test
    fun `focus and readonly evidence preserves explicit false and rejects missing or invalid fields`() {
        val root = node(1, "input", 0.0, 0.0, 100.0, 40.0) {
            put("foc", false); put("focusable", true); put("editable", false)
        }
        val item = WebViewTreeParser.parse(walkJson(1.0, root), 1.0f)!!.single()
        assertEquals(false, item.focused)
        assertEquals(true, item.focusable)
        assertEquals(false, item.editable)
        root.put("foc", "unknown").put("focusable", JSONObject.NULL).remove("editable")
        val unknown = WebViewTreeParser.parse(walkJson(1.0, root), 1.0f)!!.single()
        assertNull(unknown.focused)
        assertNull(unknown.focusable)
        assertNull(unknown.editable)
        assertEquals(false, MessageCodec.displayItemJson(unknown).has("focused"))
        assertEquals(false, MessageCodec.displayItemJson(item).getBoolean("focused"))
    }

    @Test
    fun `image and dom-only extras land in webviewDebug`() {
        val root = node(1, "img", x = 0.0, y = 0.0, w = 40.0, h = 40.0) {
            put("src", "data:image/png;base64,AAAA")
            put("isz", "375x140")
            put("zi", "5")
            put("bgi", "url(\"https://cdn/x.png\")")
            put("ph", "搜索")
        }
        val debug = WebViewTreeParser.parse(walkJson(1.0, root), density = 1.0f)!!.single().webviewDebug!!
        assertEquals("data:image/png;base64,AAAA", debug["src"])
        assertEquals("375x140", debug["imgSize"])
        assertEquals("5", debug["zIndex"])
        assertEquals("url(\"https://cdn/x.png\")", debug["bgImage"])
        assertEquals("搜索", debug["placeholder"])
    }

    @Test
    fun `rendered text metrics fill native-equivalent fields in collector coordinates`() {
        val root = node(1, "p", x = 10.0, y = 20.0, w = 120.0, h = 48.0) {
            put("ml", 2)
            put("lsp", 4.0)
            put("lc", 2)
            put("tr", true)
            put("tx", 6.0)
            put("ty", 4.0)
            put("tw", 100.0)
            put("th", 40.0)
        }
        val item = WebViewTreeParser.parse(walkJson(2.0, root), density = 4.0f)!!.single()

        assertEquals(2, item.textMaxLines)
        assertEquals(4.0f, item.lineSpacing!!, 1e-4f)
        assertEquals(2, item.lineCount)
        assertEquals(true, item.truncated)
        // Values are in the same collector-local coordinate space as frame. WebSocketServer
        // applies the common CSS -> device scale and host translation before serialization.
        assertEquals(3.0f, item.textInnerBoundsX!!, 1e-4f)
        assertEquals(2.0f, item.textInnerBoundsY!!, 1e-4f)
        assertEquals(50.0f, item.textInnerBoundsW!!, 1e-4f)
        assertEquals(20.0f, item.textInnerBoundsH!!, 1e-4f)
    }

    @Test
    fun `web-only agent diagnostics and root capture diagnostics are bounded and carried`() {
        val root = node(1, "input", x = 0.0, y = 0.0, w = 80.0, h = 30.0) {
            put("tid", "login-email")
            put("path", "body:nth-of-type(1) > input:nth-of-type(1)")
            put("ir", "semantic:input,keyboard")
            put("aD", "false")
            put("val", "user@example.test")
            put("vs", "set")
            put("box", "margin=1px 2px 3px 4px; padding=5px 6px 7px 8px")
            put("sh", "rgba(0, 0, 0, 0.2) 0px 4px 12px 0px")
            put("pb", "\"NEW\"")
            put("stack", "true")
            put("shadow", "true")
        }
        val json = JSONObject(walkJson(1.0, root))
            .put("count", 41)
            .put("truncated", false)
            .put("ms", 7.25)
            .put("doc", JSONObject()
                .put("url", "https://facet.local/youku/")
                .put("title", "仿 Youku H5")
                .put("lang", "zh")
                .put("ready", "complete")
                .put("viewport", "393x852@3"))
            .toString()

        val debug = WebViewTreeParser.parse(json, density = 1.0f)!!.single().webviewDebug!!
        assertEquals("login-email", debug["testId"])
        assertEquals("semantic:input,keyboard", debug["interactiveReasons"])
        assertEquals("user@example.test", debug["value"])
        assertEquals("set", debug["valueState"])
        assertEquals("rgba(0, 0, 0, 0.2) 0px 4px 12px 0px", debug["boxShadow"])
        assertEquals("\"NEW\"", debug["pseudoBefore"])
        assertEquals("true", debug["stackingContext"])
        assertEquals("41", debug["captureNodeCount"])
        assertEquals("7.25", debug["captureDurationMs"])
        assertEquals("https://facet.local/youku/", debug["documentUrl"])
        assertEquals("393x852@3", debug["viewport"])
    }
}
