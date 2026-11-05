package com.facet.sdk

import org.json.JSONArray
import org.json.JSONObject

/**
 * planning/188 §4.2 — 嵌入式 selector 子集（Android app plane 侧实现）。
 *
 * 与 server TS 参考实现、DeviceKit runner、iOS SDK 是**同一份语义的四个副本**，
 * 一致性由 `packages/protocol/fixtures/watcher-selector-cases.json` 的 golden 保证。
 * **改这里必须同步改 fixtures 并让四端都跑过。**
 *
 * 本文件不依赖 Android View：求值只作用于归一化的 [WatcherNode]，View 投影在
 * [AppAlertWatcher] 里做，这样求值逻辑能在 JVM 单测里直接跑 golden。
 */

class WatcherSelectorException(
    val code: String,
    override val message: String,
) : Exception(message) {
    companion object {
        fun unsupported(message: String) =
            WatcherSelectorException("E_SELECTOR_UNSUPPORTED_IN_WATCHER", message)

        fun invalid(message: String) =
            WatcherSelectorException("E_WATCHER_RULE_INVALID", message)
    }
}

/**
 * 四端归一化后的最小投影。字段为 null = 该维度不可用，**一律不参与匹配**
 * （否则 `value: ""` 会命中所有没有该属性的节点）。
 */
data class WatcherNode(
    val id: String,
    val type: String? = null,
    val testId: String? = null,
    val a11yName: String? = null,
    val label: String? = null,
    val text: String? = null,
    val children: List<WatcherNode> = emptyList(),
) {
    fun attribute(by: String): String? = when (by) {
        "testId" -> testId
        "accessibilityName" -> a11yName
        "label" -> label
        "text" -> text
        "type" -> type
        else -> null
    }

    /** 语义树前序。四端必须一致，否则 index / or 的结果会不同。 */
    fun preorder(): List<WatcherNode> {
        val out = mutableListOf(this)
        children.forEach { out.addAll(it.preorder()) }
        return out
    }
}

private sealed interface TextPattern {
    fun matches(actual: String): Boolean

    data class Str(val value: String, val exact: Boolean, val ignoreCase: Boolean) : TextPattern {
        override fun matches(actual: String): Boolean =
            if (exact) actual.equals(value, ignoreCase) else actual.contains(value, ignoreCase)
    }

    data class Regex(val source: String, val flags: String) : TextPattern {
        private val compiled: kotlin.text.Regex? = runCatching {
            val options = mutableSetOf<RegexOption>()
            if (flags.contains("i")) options.add(RegexOption.IGNORE_CASE)
            if (flags.contains("m")) options.add(RegexOption.MULTILINE)
            if (flags.contains("s")) options.add(RegexOption.DOT_MATCHES_ALL)
            kotlin.text.Regex(source, options)
        }.getOrNull()

        override fun matches(actual: String): Boolean = compiled?.containsMatchIn(actual) ?: false
    }

    companion object {
        fun parse(raw: Any?): TextPattern {
            // 裸字符串 = 精确匹配（与 TS 参考实现的 `typeof pattern === 'string'` 分支一致）
            if (raw is String) return Str(raw, exact = true, ignoreCase = false)
            val obj = raw as? JSONObject
                ?: throw WatcherSelectorException.invalid("match.value must be a string or TextPattern")
            return when (obj.optString("kind")) {
                "string" -> {
                    if (!obj.has("value")) {
                        throw WatcherSelectorException.invalid("TextPattern.string requires value")
                    }
                    Str(
                        obj.getString("value"),
                        exact = obj.optBoolean("exact", false),
                        ignoreCase = obj.optBoolean("ignoreCase", false),
                    )
                }
                "regex" -> {
                    val source = obj.optString("source")
                    if (source.isEmpty()) {
                        throw WatcherSelectorException.invalid("TextPattern.regex requires a non-empty source")
                    }
                    Regex(source, obj.optString("flags", ""))
                }
                else -> throw WatcherSelectorException.invalid(
                    "unknown TextPattern kind: ${obj.optString("kind")}"
                )
            }
        }
    }
}

object WatcherSelector {
    val supportedOps = setOf("match", "and", "or", "descendant", "index")
    val supportedMatchBy = setOf("testId", "accessibilityName", "label", "text", "type")

    /**
     * 在 [scope] 子树内求值。不支持的 op / by 抛错，绝不静默返回空集——
     * 静默会让规则看起来生效而实际没有，是最难排查的失败模式。
     */
    fun evaluate(expr: JSONObject, scope: WatcherNode): List<WatcherNode> {
        val op = expr.optString("op").takeIf { it.isNotEmpty() }
            ?: throw WatcherSelectorException.unsupported("selector node has no op")
        if (op !in supportedOps) {
            throw WatcherSelectorException.unsupported(
                "selector op \"$op\" is not supported in watcher rules"
            )
        }

        return when (op) {
            "match" -> {
                val by = expr.optString("by").takeIf { it.isNotEmpty() }
                    ?: throw WatcherSelectorException.invalid("match requires by")
                if (by !in supportedMatchBy) {
                    throw WatcherSelectorException.unsupported(
                        "match.by \"$by\" is not supported in watcher rules"
                    )
                }
                if (!expr.has("value")) {
                    throw WatcherSelectorException.invalid("match requires value")
                }
                val pattern = TextPattern.parse(expr.get("value"))
                scope.preorder().filter { node ->
                    val actual = node.attribute(by) ?: return@filter false
                    pattern.matches(actual)
                }
            }

            "and" -> {
                val items = itemsOf(expr, "and")
                var acc: List<WatcherNode>? = null
                for (item in items) {
                    val hit = evaluate(item, scope)
                    acc = if (acc == null) hit else {
                        val ids = hit.map { it.id }.toSet()
                        acc.filter { it.id in ids }
                    }
                    if (acc.isEmpty()) break
                }
                acc ?: emptyList()
            }

            "or" -> {
                val items = itemsOf(expr, "or")
                val seen = mutableSetOf<String>()
                val hits = mutableListOf<WatcherNode>()
                for (item in items) {
                    for (node in evaluate(item, scope)) {
                        if (seen.add(node.id)) hits.add(node)
                    }
                }
                // 按前序重排，保证与 items 书写顺序无关（四端一致的前提）
                val order = scope.preorder().withIndex().associate { it.value.id to it.index }
                hits.sortedBy { order[it.id] ?: 0 }
            }

            "descendant" -> {
                val parent = expr.optJSONObject("parent")
                val child = expr.optJSONObject("child")
                if (parent == null || child == null) {
                    throw WatcherSelectorException.invalid("descendant requires both parent and child")
                }
                val seen = mutableSetOf<String>()
                val out = mutableListOf<WatcherNode>()
                for (p in evaluate(parent, scope)) {
                    for (c in evaluate(child, p)) {
                        if (c.id != p.id && seen.add(c.id)) out.add(c)
                    }
                }
                out
            }

            "index" -> {
                val base = expr.optJSONObject("base")
                    ?: throw WatcherSelectorException.invalid("index requires base")
                if (!expr.has("index")) {
                    throw WatcherSelectorException.invalid("index must be an integer >= 0")
                }
                val index = expr.optInt("index", -1)
                if (index < 0) {
                    throw WatcherSelectorException.invalid("index must be an integer >= 0")
                }
                val hits = evaluate(base, scope)
                // 越界返回空集，不 clamp——clamp 会静默点错元素
                if (index < hits.size) listOf(hits[index]) else emptyList()
            }

            else -> throw WatcherSelectorException.unsupported("unhandled op $op")
        }
    }

    private fun itemsOf(expr: JSONObject, op: String): List<JSONObject> {
        val array: JSONArray = expr.optJSONArray("items")
            ?: throw WatcherSelectorException.invalid("$op.items must be a non-empty array")
        if (array.length() == 0) {
            throw WatcherSelectorException.invalid("$op.items must be a non-empty array")
        }
        return (0 until array.length()).map { array.getJSONObject(it) }
    }

    /** 命中时用的维度。a11y 维度优先上报，便于一眼看出规则稳不稳。 */
    fun primaryMatchBy(expr: JSONObject): String = when (expr.optString("op")) {
        "match" -> expr.optString("by").ifEmpty { "text" }
        "and", "or" -> {
            val items = expr.optJSONArray("items")
            var result: String? = null
            if (items != null) {
                for (preferred in listOf("testId", "accessibilityName")) {
                    for (i in 0 until items.length()) {
                        if (primaryMatchBy(items.getJSONObject(i)) == preferred) {
                            result = preferred
                            break
                        }
                    }
                    if (result != null) break
                }
                if (result == null && items.length() > 0) {
                    result = primaryMatchBy(items.getJSONObject(0))
                }
            }
            result ?: "text"
        }
        "descendant" -> expr.optJSONObject("child")?.let { primaryMatchBy(it) } ?: "text"
        "index" -> expr.optJSONObject("base")?.let { primaryMatchBy(it) } ?: "text"
        else -> "text"
    }
}
