package com.facet.sdk

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * planning/188 §7.1 — 跨端一致性 golden。
 *
 * 消费 `sdk/fixtures/watcher-selector-cases.json`，与 server TS 参考实现、
 * DeviceKit runner、iOS SDK 用**同一份**用例。任一端跑不过，就是那端的实现漂了。
 */
class WatcherSelectorConformanceTest {

    private fun fixturesFile(): File? {
        var dir = File(System.getProperty("user.dir") ?: ".").absoluteFile
        repeat(8) {
            val candidate = File(dir, "sdk/fixtures/watcher-selector-cases.json")
            if (candidate.exists()) return candidate
            dir = dir.parentFile ?: return null
        }
        return null
    }

    private fun loadFixtures(): JSONObject? =
        fixturesFile()?.let { JSONObject(it.readText()) }

    private fun node(raw: JSONObject): WatcherNode {
        val childrenArray = raw.optJSONArray("children") ?: JSONArray()
        return WatcherNode(
            id = raw.optString("id"),
            type = raw.optString("type").takeIf { it.isNotEmpty() },
            testId = raw.optString("testId").takeIf { it.isNotEmpty() },
            a11yName = raw.optString("a11yName").takeIf { it.isNotEmpty() },
            label = raw.optString("label").takeIf { it.isNotEmpty() },
            text = raw.optString("text").takeIf { it.isNotEmpty() },
            children = (0 until childrenArray.length()).map { node(childrenArray.getJSONObject(it)) },
        )
    }

    @Test
    fun `selector cases match the shared golden`() {
        val fixtures = loadFixtures()
        // 找不到 fixtures 就 skip 而不是假通过——静默跳过等于没有这道门禁。
        assumeTrue("golden fixtures not found; run from within the facet2 repo", fixtures != null)
        val trees = fixtures!!.getJSONObject("trees")
        val cases = fixtures.getJSONArray("cases")
        assertTrue("fixtures look truncated", cases.length() >= 10)

        for (i in 0 until cases.length()) {
            val testCase = cases.getJSONObject(i)
            val name = testCase.optString("name")
            val scope = node(trees.getJSONObject(testCase.getString("tree")))
            val selector = testCase.getJSONObject("selector")
            val expect = testCase.getJSONObject("expect")

            val expectedError = expect.optString("error").takeIf { it.isNotEmpty() }
            if (expectedError != null) {
                val error = runCatching { WatcherSelector.evaluate(selector, scope) }.exceptionOrNull()
                assertTrue("$name: expected the evaluator to reject this selector",
                    error is WatcherSelectorException)
                assertEquals(name, expectedError, (error as WatcherSelectorException).code)
                continue
            }

            val expectedArray = expect.optJSONArray("matched") ?: JSONArray()
            val expected = (0 until expectedArray.length()).map { expectedArray.getString(it) }
            assertEquals(name, expected, WatcherSelector.evaluate(selector, scope).map { it.id })
        }
    }

    @Test
    fun `evaluation order matches the shared golden`() {
        val fixtures = loadFixtures()
        assumeTrue("golden fixtures not found", fixtures != null)
        val orderCases = fixtures!!.getJSONArray("orderCases")

        for (i in 0 until orderCases.length()) {
            val orderCase = orderCases.getJSONObject(i)
            val name = orderCase.optString("name")
            val rawRules = orderCase.getJSONArray("rules")
            val rules = (0 until rawRules.length()).map { idx ->
                val raw = rawRules.getJSONObject(idx)
                AppAlertRule(
                    name = raw.getString("name"),
                    priority = raw.optInt("priority", 0),
                    enabled = raw.optBoolean("enabled", true),
                    watch = JSONObject().put("op", "match").put("by", "testId").put("value", "x"),
                    tap = JSONObject().put("op", "match").put("by", "testId").put("value", "y"),
                    allowTextOnlyMatch = false,
                )
            }
            val config = AppAlertWatcherConfig(true, rules, true, JSONObject())
            val expectedArray = orderCase.getJSONObject("expect").getJSONArray("order")
            val expected = (0 until expectedArray.length()).map { expectedArray.getString(it) }
            assertEquals(name, expected, config.evaluationOrder.map { it.name })
        }
    }

    /** a11y 优先：纯文案规则必须被拒，除非显式承认脆弱性。 */
    @Test
    fun `text only rules require explicit opt in`() {
        val textOnly = JSONObject()
            .put("name", "text-only")
            .put("watch", JSONObject().put("op", "match").put("by", "text").put("value", "确认"))
            .put(
                "action",
                JSONObject().put(
                    "tap",
                    JSONObject().put("op", "match").put("by", "label").put("value", "取消"),
                ),
            )

        assertTrue(
            "text-only rule must be rejected by default",
            runCatching { AppAlertRule.parse(textOnly) }.exceptionOrNull() is WatcherSelectorException,
        )

        val allowed = JSONObject(textOnly.toString()).put("allowTextOnlyMatch", true)
        AppAlertRule.parse(allowed) // 不应抛
    }

    @Test
    fun `unsupported op is rejected rather than silently matching nothing`() {
        val selector = JSONObject()
            .put("op", "pick")
            .put("base", JSONObject().put("op", "match").put("by", "type").put("value", "button"))
            .put("strategy", "first")
        val error = runCatching { WatcherSelector.evaluate(selector, WatcherNode(id = "r")) }
            .exceptionOrNull() as? WatcherSelectorException
        assertEquals("E_SELECTOR_UNSUPPORTED_IN_WATCHER", error?.code)
    }

    @Test
    fun `duplicate rule names are rejected`() {
        val rule = JSONObject()
            .put("name", "dup")
            .put("watch", JSONObject().put("op", "match").put("by", "type").put("value", "alert"))
            .put(
                "action",
                JSONObject().put(
                    "tap",
                    JSONObject().put("op", "match").put("by", "label").put("value", "OK"),
                ),
            )
        val config = JSONObject().put("rules", JSONArray().put(rule).put(JSONObject(rule.toString())))
        val error = runCatching { AppAlertWatcherConfig.parse(config) }
            .exceptionOrNull() as? WatcherSelectorException
        assertTrue("expected a duplicate-name rejection", error?.message?.contains("duplicate rule name") == true)
    }

    /**
     * CR 28889494 #5 —— 规则校验也跑 golden，兑现 fixtures 头部「四端各跑一遍」。
     *
     * 此前只消费 `cases` 与 `orderCases`，`ruleCases` 用手写用例替代——于是 fixtures 里
     * 新增一条规则校验场景，移动端**不会自动跟进**，四端一致性只在 selector 求值那半成立。
     * 手写用例保留（它们钉的是 parse 的报错形状），这里补的是与其余三端共用同一份输入。
     */
    @Test
    fun `rule validation matches golden fixtures`() {
        val fixtures = loadFixtures()
        assumeTrue("golden fixtures not found; run from within the facet2 repo", fixtures != null)
        val ruleCases = fixtures!!.getJSONArray("ruleCases")
        assertTrue("ruleCases look truncated", ruleCases.length() >= 5)

        for (i in 0 until ruleCases.length()) {
            val ruleCase = ruleCases.getJSONObject(i)
            val name = ruleCase.optString("name", "<unnamed>")
            val raw = ruleCase.getJSONObject("rule")
            val shouldBeValid = ruleCase.getJSONObject("expect").getBoolean("valid")

            val error = runCatching { AppAlertRule.parse(raw) }.exceptionOrNull()
            if (shouldBeValid) {
                assertTrue("should accept: $name (got $error)", error == null)
            } else {
                // 只断言「被拒」，不比对错误码字符串——Kotlin 侧的异常表示与 TS 的 code
                // 不是同一套，强行对齐会把测试变成对实现细节的复写。
                assertTrue("should reject: $name", error != null)
            }
        }
    }
}
