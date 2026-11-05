package com.facet.sdk

import android.app.Activity
import android.view.View
import android.view.ViewTreeObserver
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean
import org.json.JSONObject

/**
 * planning/188 §4.4 — L1 信号层（Android）。
 *
 * 与 iOS 的 `willResignActive` 对位的是 **`onWindowFocusChanged(false)` 而 Activity 仍 RESUMED**：
 * 系统弹窗 / 权限框会夺走窗口焦点，但**不一定触发 `onPause`**，所以焦点比生命周期更准。
 *
 * 信号**宁滥勿缺**（§4.4.3）：下拉通知栏、来电、最近任务也会夺焦。这不影响正确性——
 * 信号只负责触发一次确认，判别交给 selector 匹配。误报代价是一次多余的树遍历。
 *
 * 注意与 iOS 的能力差异：Android 的**系统**弹窗 app plane 既看不见也点不了（需 UiAutomator，
 * 188 非目标）。所以这条信号在 Android 上的价值是**让上层知道发生了什么**，
 * 以及触发 app 内弹层的确认；系统弹窗的处置仍需另开规划。
 */
object AlertSignalEmitter {
    const val SUSPECTED_TAG = "facet.alert.systemAlertSuspected"

    /** 推给宿主机的 SDK 事件名（与 EventStore 的 tag 分开：一个是拉、一个是推）。 */
    const val SUSPECTED_EVENT = "alertSuspected"

    /**
     * 由 transport 注入的推送口，与 `DevicePluginRuntime` 的 eventSender 同款。
     *
     * **必须推、不能只记 EventStore**：EventStore 是拉模型（`getEvents`），而这条信号要
     * 覆盖的恰恰是「没有命令流」的空窗期——那时没有人会来拉。只记不推等于链路空转。
     */
    @Volatile
    @JvmStatic
    var eventSender: ((String, JSONObject) -> Unit)? = null

    private val installed = AtomicBoolean(false)
    private var watched: WeakReference<Activity>? = null
    private var listener: ViewTreeObserver.OnWindowFocusChangeListener? = null

    /**
     * 由既有的 `onActivityResumedCallback` 串联调用——**不抢那个回调**
     * （它已经被 interactionMonitor 占用，直接赋值会把对方顶掉）。
     */
    fun onActivityResumed(activity: Activity) {
        installed.set(true)
        attach(activity)
    }

    /** 是否已经在观察（供诊断）。 */
    val isInstalled: Boolean get() = installed.get()

    private fun attach(activity: Activity) {
        detach()
        val decor: View = activity.window?.decorView ?: return
        val l = ViewTreeObserver.OnWindowFocusChangeListener { hasFocus ->
            // 只在「失焦但 Activity 还在前台」时发信号；真正切走会伴随 onPause/onStop。
            if (!hasFocus && ActivityTracker.currentActivity() === activity) {
                emit("window-focus-lost-while-resumed")
            }
        }
        runCatching {
            decor.viewTreeObserver.takeIf { it.isAlive }?.addOnWindowFocusChangeListener(l)
            watched = WeakReference(activity)
            listener = l
        }
    }

    private fun detach() {
        val activity = watched?.get()
        val l = listener
        if (activity != null && l != null) {
            runCatching {
                activity.window?.decorView?.viewTreeObserver
                    ?.takeIf { it.isAlive }
                    ?.removeOnWindowFocusChangeListener(l)
            }
        }
        watched = null
        listener = null
    }

    /**
     * 发一条「疑似系统弹窗」信号。也供权限请求 hook 调用。
     *
     * 两条路都走：EventStore 供事后诊断，eventSender 供实时驱动。
     */
    fun emit(reason: String) {
        val params = mapOf(
            "reason" to reason,
            // Android 的系统弹窗 app plane 点不了，明确告诉上层这只是可观测信号。
            "confirmVia" to "app-plane",
        )
        EventStore.record(SUSPECTED_TAG, params)
        eventSender?.invoke(SUSPECTED_EVENT, JSONObject(params))
    }
}
