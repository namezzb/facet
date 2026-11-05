package com.facet.sdk

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewTreeObserver
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import org.json.JSONObject

/**
 * planning/335 P3 —— 「界面树变了」信号。
 *
 * 服务端的 `/automation/wait` 原本每 300ms 抓一整帧，界面静止时也照抓不误；有了这条信号，
 * 它就能在界面**真的变了**的那一刻醒来重抓，静止时只按兜底节奏抓。信号只表达「可能变了」，
 * 判定仍在服务端 selector 求值——误报的代价是一次多余的抓帧，漏报由兜底定时收敛。
 *
 * 看两件事：
 * - **布局**（`OnGlobalLayoutListener`）：节点出现/消失、可见性、尺寸、文本换行——
 *   等待面关心的几乎都会引起一次 layout。**不挂 `OnDrawListener`**：视频页每帧都 draw，
 *   那等于没过滤，服务端会被叫醒成固定高频。
 * - **窗口焦点**（`OnWindowFocusChangeListener`）：Dialog 是独立窗口，它的布局 Activity
 *   的 decor 看不见；但它弹出 / 关闭会让 Activity 窗口失焦 / 得焦，借这个补上。
 *   不抢焦点的 PopupWindow、Toast 窗口仍看不见——那部分靠服务端兜底定时。
 *
 * **节流而不是去抖**：首沿立即推，100ms 窗口内的后续变化合并成一条尾沿（见 `schedule`）。
 * 去抖（等安静下来再推）在列表惯性滑动时会一直不推，等待方反而更晚醒。
 */
object ViewTreeChangeEmitter {
    /** 与服务端 `automation/view-change.ts` 的事件名一致。 */
    const val EVENT = "viewTreeChanged"

    private const val THROTTLE_MS = 100L

    private val handler = Handler(Looper.getMainLooper())
    private val seq = AtomicLong(0)
    private val scheduled = AtomicBoolean(false)
    /** 只在主线程读写（布局回调与 Handler 都在主线程）。 */
    private var lastEmitAt = 0L

    private var watched: WeakReference<View>? = null
    private var layoutListener: ViewTreeObserver.OnGlobalLayoutListener? = null
    private var focusListener: ViewTreeObserver.OnWindowFocusChangeListener? = null

    /**
     * 由既有的 `onActivityResumedCallback` 串联调用（与 AlertSignalEmitter 同一处，不另抢回调）。
     *
     * 挂上就**立刻推一条**：服务端靠「收到过这台设备的信号」判断它会不会发，
     * 从没收到过就一直按老的定时轮询——不补这一条，新连上的设备在第一次布局之前都享受不到。
     */
    fun onActivityResumed(activity: Activity) {
        attach(activity)
        emit("resumed")
    }

    /**
     * planning/335 —— **自渲染框架的入口**。Flutter / Compose / WebView 的内容变化不走宿主
     * View 的布局回调，由各自的接入层（facet_flutter 插件、WebView DOM 脚本…）探测到变化后调这里，
     * 与布局信号走同一套节流、同一条推送。`source` 进载荷的 reason，便于诊断是谁报的。
     * 任意线程可调：统一切回主线程，节流状态只在主线程读写。
     */
    @JvmStatic
    fun noteChange(source: String) {
        if (Looper.myLooper() == Looper.getMainLooper()) schedule(source) else handler.post { schedule(source) }
    }

    private fun attach(activity: Activity) {
        detach()
        val decor: View = activity.window?.decorView ?: return
        val layout = ViewTreeObserver.OnGlobalLayoutListener {
            schedule("layout")
            // planning/335: 新出现的 WebView 尽早装 DOM 变化信号的桥（只对之后提交的页面生效）。
            com.facet.sdk.webview.WebViewChangeSignal.scan(decor, SystemClock.uptimeMillis())
        }
        val focus = ViewTreeObserver.OnWindowFocusChangeListener { schedule("window-focus") }
        runCatching {
            val vto = decor.viewTreeObserver.takeIf { it.isAlive } ?: return
            vto.addOnGlobalLayoutListener(layout)
            vto.addOnWindowFocusChangeListener(focus)
            watched = WeakReference(decor)
            layoutListener = layout
            focusListener = focus
        }
    }

    private fun detach() {
        val decor = watched?.get()
        if (decor != null) {
            runCatching {
                val vto = decor.viewTreeObserver.takeIf { it.isAlive }
                layoutListener?.let { vto?.removeOnGlobalLayoutListener(it) }
                focusListener?.let { vto?.removeOnWindowFocusChangeListener(it) }
            }
        }
        watched = null
        layoutListener = null
        focusListener = null
    }

    /**
     * **首沿立即推，窗口内的后续变化合并成一条尾沿。**
     *
     * 第一版只有尾沿（首次变化后等 100ms 再推），那 100ms 原样加在等待方的检测延迟上——
     * 2026-09-23 MI 8 实测延迟 5s 弹层的检测延迟从轮询时的 404ms 涨到 713ms。弹层出现往往就是
     * 一次布局，首沿直接推出去；之后 100ms 内的变化（动画、列表惯性）合并成一条尾沿，
     * 上限仍是 10 条/秒。
     */
    private fun schedule(reason: String) {
        val now = SystemClock.uptimeMillis()
        if (now - lastEmitAt >= THROTTLE_MS && !scheduled.get()) {
            lastEmitAt = now
            emit(reason)
            return
        }
        if (!scheduled.compareAndSet(false, true)) return
        val wait = (THROTTLE_MS - (now - lastEmitAt)).coerceAtLeast(0L)
        handler.postDelayed({
            scheduled.set(false)
            lastEmitAt = SystemClock.uptimeMillis()
            emit(reason)
        }, wait)
    }

    private fun emit(reason: String) {
        DevicePluginRuntime.broadcastTransportEvent(
            EVENT,
            JSONObject().put("seq", seq.incrementAndGet()).put("reason", reason),
        )
    }
}
