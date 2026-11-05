package com.facet.sdk

import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.Switch
import android.widget.TextView
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import org.json.JSONArray
import org.json.JSONObject

/**
 * planning/188 Phase 4 — Android app plane 弹窗 watcher。
 *
 * 与 iOS SDK 同构：自绘弹层只有进程内看得清；触发只在请求闸门，**没有定时轮询**。
 *
 * Android 的**系统**弹窗需要 UiAutomator / AccessibilityService，不在本规划内——
 * 这里拿到的是「App 内弹层自动处置」，这也是 Android 第一次有弹窗自动处置能力。
 */

data class AppAlertRule(
    val name: String,
    val priority: Int,
    val enabled: Boolean,
    val watch: JSONObject,
    val tap: JSONObject,
    val allowTextOnlyMatch: Boolean,
) {
    companion object {
        fun parse(raw: JSONObject): AppAlertRule {
            val name = raw.optString("name")
            if (name.isEmpty()) {
                throw WatcherSelectorException.invalid("rule name must be a non-empty string")
            }
            val watch = raw.optJSONObject("watch")
                ?: throw WatcherSelectorException.invalid("rule $name: watch is required")
            val tap = raw.optJSONObject("action")?.optJSONObject("tap")
                ?: throw WatcherSelectorException.invalid("rule $name: action.tap is required")

            val allowTextOnly = raw.optBoolean("allowTextOnlyMatch", false)
            if (!allowTextOnly) {
                val textOnly = setOf("label", "text")
                val dims = listOf(
                    WatcherSelector.primaryMatchBy(watch),
                    WatcherSelector.primaryMatchBy(tap),
                )
                if (dims.all { it in textOnly }) {
                    throw WatcherSelectorException.invalid(
                        "rule $name: matches only on label/text, which drifts with locale and copy. " +
                            "Prefer testId / accessibilityName, or set allowTextOnlyMatch: true."
                    )
                }
            }
            return AppAlertRule(
                name = name,
                priority = raw.optInt("priority", 0),
                enabled = raw.optBoolean("enabled", true),
                watch = watch,
                tap = tap,
                allowTextOnlyMatch = allowTextOnly,
            )
        }
    }
}

data class AppAlertHandledRecord(
    val ruleName: String,
    val matchedBy: String,
    val alertLabel: String,
    val actionTaken: String,
    val at: String,
    /**
     * 188 —— 哪一层触发的。闸门（L2）由本端自报（只有它知道）；清场 / 信号确认走 RPC
     * 进来，由发起方在参数里给。没有它，L1 与 L2 的记录长得一模一样。
     */
    val trigger: String? = null,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("ruleName", ruleName)
        // 与 device plane / iOS 的记录同构
        put("plane", "app")
        put("matchedBy", matchedBy)
        put("alertLabel", alertLabel)
        put("actionTaken", actionTaken)
        put("at", at)
        trigger?.let { put("trigger", it) }
    }
}

data class AppAlertWatcherConfig(
    val enabled: Boolean,
    val rules: List<AppAlertRule>,
    val gateOnCommand: Boolean,
    val raw: JSONObject,
) {
    /** priority 降序 → name 字典序；首个命中生效。与其余三端同序。 */
    val evaluationOrder: List<AppAlertRule>
        get() = rules.filter { it.enabled }
            .sortedWith(compareByDescending<AppAlertRule> { it.priority }.thenBy { it.name })

    companion object {
        val disabled = AppAlertWatcherConfig(
            enabled = false,
            rules = emptyList(),
            gateOnCommand = true,
            raw = JSONObject().put("enabled", false).put("rules", JSONArray()).put("gateOnCommand", true),
        )

        fun parse(raw: JSONObject): AppAlertWatcherConfig {
            val rules = mutableListOf<AppAlertRule>()
            val seen = mutableSetOf<String>()
            val array = raw.optJSONArray("rules") ?: JSONArray()
            for (i in 0 until array.length()) {
                val rule = AppAlertRule.parse(array.getJSONObject(i))
                if (!seen.add(rule.name)) {
                    throw WatcherSelectorException.invalid("duplicate rule name: ${rule.name}")
                }
                rules.add(rule)
            }
            return AppAlertWatcherConfig(
                enabled = raw.optBoolean("enabled", false),
                rules = rules,
                gateOnCommand = raw.optBoolean("gateOnCommand", true),
                raw = raw,
            )
        }
    }
}

object AppAlertWatcher {
    /** 只闸「会被弹层干扰」的方法。截图不闸——截图本就该拍到弹层。 */
    private val gatedMethods = setOf(
        "getHierarchySnapshot",
        "inputCommand",
        "selectView",
        "getViewDetail",
    )

    private const val MAX_HANDLED_LOG = 20

    private val lock = Any()
    private var storedConfig: AppAlertWatcherConfig = AppAlertWatcherConfig.disabled
    private val handledLog = mutableListOf<AppAlertHandledRecord>()

    private val timestampFormat = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US).apply {
        timeZone = TimeZone.getTimeZone("UTC")
    }

    val config: AppAlertWatcherConfig
        get() = DebugLeases.watcherOverride() ?: synchronized(lock) { storedConfig }

    val lastHandled: List<AppAlertHandledRecord>
        get() = synchronized(lock) { handledLog.toList() }

    fun update(next: AppAlertWatcherConfig) {
        synchronized(lock) { storedConfig = next }
    }

    fun shouldGate(method: String): Boolean {
        val current = config
        if (!current.enabled || !current.gateOnCommand || current.rules.isEmpty()) return false
        return method in gatedMethods
    }

    fun statePayload(): JSONObject = JSONObject().apply {
        put("config", config.raw)
        put("lastHandled", JSONArray().also { arr -> lastHandled.forEach { arr.put(it.toJson()) } })
    }

    /**
     * 处置一次并返回记录。必须在主线程调用（View 遍历与点击的前提）。
     * 没有递归——若确有连环弹层，下一条命令的闸门会接着处置。
     */
    fun handleIfNeeded(trigger: String? = null, requiredHolder: String? = null, rootProvider: () -> View?): List<AppAlertHandledRecord> {
        val current = config
        if (!current.enabled || current.rules.isEmpty()) return emptyList()

        val root = rootProvider() ?: return emptyList()
        val views = mutableMapOf<String, View>()
        val scope = project(root, views, intArrayOf(0))

        for (rule in current.evaluationOrder) {
            try {
                val watched = WatcherSelector.evaluate(rule.watch, scope)
                if (watched.isEmpty()) continue
                val targets = WatcherSelector.evaluate(rule.tap, scope)
                if (targets.isEmpty()) continue
                // strict：多命中拒绝动手。自绘弹层误点代价远大于系统弹窗。
                if (targets.size > 1) continue
                val view = views[targets[0].id] ?: continue
                if (requiredHolder != null && !DebugLeases.owned(requiredHolder)) return emptyList()
                if (config !== current) return emptyList()
                if (!view.isEnabled || !view.performClick()) continue

                val record = AppAlertHandledRecord(
                    ruleName = rule.name,
                    matchedBy = WatcherSelector.primaryMatchBy(rule.watch),
                    alertLabel = watched[0].label ?: watched[0].text.orEmpty(),
                    actionTaken = "tap(${targets[0].testId ?: targets[0].label ?: targets[0].id})",
                    at = timestampFormat.format(Date()),
                    trigger = trigger,
                )
                append(record)
                return listOf(record)
            } catch (e: WatcherSelectorException) {
                // 规则非法：跳过并留痕，不静默
                EventStore.record(
                    "facet.alertWatcher.ruleRejected",
                    mapOf("rule" to rule.name, "error" to e.message),
                )
                continue
            }
        }
        return emptyList()
    }

    private fun append(record: AppAlertHandledRecord) {
        synchronized(lock) {
            handledLog.add(record)
            while (handledLog.size > MAX_HANDLED_LOG) handledLog.removeAt(0)
        }
    }

    /** 把 View 子树投影成归一化节点。只投影传入的候选子树——**不扫全树**（188 §4.3）。 */
    internal fun project(view: View, views: MutableMap<String, View>, counter: IntArray): WatcherNode {
        counter[0] += 1
        val id = "v${counter[0]}"
        views[id] = view

        val testId = runCatching {
            if (view.id != View.NO_ID) view.resources.getResourceEntryName(view.id) else null
        }.getOrNull()
        val a11y = view.contentDescription?.toString()?.takeIf { it.isNotEmpty() }
        val text = (view as? TextView)?.text?.toString()?.takeIf { it.isNotEmpty() }

        val children = if (view is ViewGroup) {
            (0 until view.childCount).mapNotNull { view.getChildAt(it) }
                .map { project(it, views, counter) }
        } else {
            emptyList()
        }

        return WatcherNode(
            id = id,
            type = normalizedType(view),
            testId = testId,
            a11yName = a11y,
            label = a11y ?: text,
            text = text ?: a11y,
            children = children,
        )
    }

    /** 归一化控件类型，与其余三端对齐。 */
    internal fun normalizedType(view: View): String = when {
        view is Button -> "button"
        view is Switch -> "switch"
        view is EditText -> "textfield"
        view is ImageView -> "image"
        view is TextView -> "statictext"
        else -> {
            val name = view.javaClass.simpleName.lowercase(Locale.US)
            when {
                name.contains("alert") -> "alert"
                name.contains("sheet") -> "sheet"
                name.contains("dialog") -> "dialog"
                else -> "other"
            }
        }
    }
}
