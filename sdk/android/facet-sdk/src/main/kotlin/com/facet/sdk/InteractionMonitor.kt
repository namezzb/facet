package com.facet.sdk

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.text.Editable
import android.text.TextWatcher
import android.util.Log
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.widget.EditText
import android.widget.TextView
import org.json.JSONObject
import kotlin.math.abs
import kotlin.math.sqrt

/**
 * Monitors user interactions (physical touches on the device screen) and reports them
 * via a callback. The WebSocketServer hooks this up to broadcast `userInteraction` events.
 *
 * Uses Window.Callback wrapping to observe touch events without interfering with normal handling.
 */
internal class InteractionMonitor(
    private val onInteraction: (JSONObject) -> Unit,
    /**
     * 人手直接摸屏幕的**流式**触点（planning/32 sources.device）。
     *
     * 与 `onInteraction` 分开是因为二者节奏与用途不同：那条攒到抬手才判定
     * tap/longPress/swipe 发一条，对遥测够用；但远端看 LiveView 的人要的是**过程**，
     * 只在松手时闪一下等于没有。这条按 down/move/up 实时发。
     */
    private val onDeviceTouch: (JSONObject) -> Unit = {},
) {
    private val handler = Handler(Looper.getMainLooper())
    private var originalCallback: Window.Callback? = null
    private var wrappedWindow: Window? = null
    private var pendingInputCommandId: String? = null
    private var textDebounceRunnable: Runnable? = null
    private val textWatchers = mutableMapOf<EditText, TextWatcher>()

    fun start(activity: Activity) {
        handler.post {
            wrapWindowCallback(activity.window)
            installTextWatchers(activity.window.decorView)
        }
    }

    fun stop() {
        handler.post {
            restoreWindowCallback()
            removeTextWatchers()
        }
    }

    fun setPendingInputCommandId(id: String?) {
        pendingInputCommandId = id
    }

    // region Window.Callback wrapping

    private fun wrapWindowCallback(window: Window) {
        if (wrappedWindow != null) return
        wrappedWindow = window
        originalCallback = window.callback
        val gestureDetector = GestureDetector(window.context, GestureListener())

        window.callback = object : Window.Callback by originalCallback!!, PassiveWindowCallback {
            override val delegate: Window.Callback = originalCallback!!
            override fun dispatchTouchEvent(event: MotionEvent?): Boolean {
                if (event != null) {
                    gestureDetector.onTouchEvent(event)
                    handleSwipeDetection(event)
                    emitDeviceTouch(event, window)
                }
                return delegate.dispatchTouchEvent(event)
            }
        }
    }

    private fun restoreWindowCallback() {
        val window = wrappedWindow ?: return
        val orig = originalCallback ?: return
        if (window.callback !== orig) {
            window.callback = orig
        }
        wrappedWindow = null
        originalCallback = null
    }

    // endregion

    // region Gesture detection

    private var touchDownX = 0f
    private var touchDownY = 0f

    private fun handleSwipeDetection(event: MotionEvent) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                touchDownX = event.x
                touchDownY = event.y
            }
            MotionEvent.ACTION_UP -> {
                val dx = event.x - touchDownX
                val dy = event.y - touchDownY
                val distance = sqrt(dx * dx + dy * dy)
                if (distance > 50) {
                    val direction = if (abs(dx) > abs(dy)) {
                        if (dx > 0) "right" else "left"
                    } else {
                        if (dy > 0) "down" else "up"
                    }
                    emitSwipe(touchDownX, touchDownY, direction, distance)
                }
            }
        }
    }

    // endregion

    // region 流式物理触点（sources.device）

    /** 静音窗口截止时刻（SystemClock.uptimeMillis 口径）。见 muteDeviceTouch。 */
    private var deviceTouchMutedUntil = 0L
    private var deviceTouchId: String? = null
    private var deviceTouchSeq = 0L
    private var lastSentDp: Pair<Float, Float>? = null

    /**
     * 坐标单位是 **dp**（px / density），与 InputCommand、hit-test、device.screen 全一致。
     * 用 rawX/rawY 而不是 x/y：后者相对窗口，多窗口/悬浮窗时会带偏移，而这条流要落到
     * LiveView 的全屏坐标系里。
     */
    /**
     * 注入回声静音：接下来 [durationMs] 内的物理触点不画、也不上报。
     *
     * server 在注入**之前**调这个。从 LiveView 注入的输入在 OS 层产生的就是真实触摸，
     * 这里分不清「是人手还是我们自己注入的」——不打招呼的话，用户在 LiveView 上拖一下，
     * 设备端会把它当人手再画一遍，屏幕上多出一条慢半拍的回声。
     *
     * 用 uptimeMillis 而不是 wall clock：与 MotionEvent.eventTime 同一口径，
     * 也不会被改系统时间 / NTP 校时打乱。
     */
    fun muteDeviceTouch(durationMs: Long) {
        if (durationMs <= 0L) return
        deviceTouchMutedUntil = android.os.SystemClock.uptimeMillis() + durationMs
    }

    private fun emitDeviceTouch(event: MotionEvent, window: Window) {
        if (android.os.SystemClock.uptimeMillis() < deviceTouchMutedUntil) {
            // 静音窗口内整笔当没发生。连 deviceTouchId 都不建 —— 否则窗口一结束
            // 会拿一个「没有 down 的半截」接着画。
            return
        }
        val density = hostDensity()
        val xDp = event.rawX / density
        val yDp = event.rawY / density

        val phase = when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> "began"
            MotionEvent.ACTION_MOVE -> "moved"
            MotionEvent.ACTION_UP -> "ended"
            MotionEvent.ACTION_CANCEL -> "cancelled"
            else -> return
        }

        if (phase == "began") {
            deviceTouchSeq += 1
            deviceTouchId = "dev-${System.currentTimeMillis()}-$deviceTouchSeq"
            lastSentDp = null
        }
        val id = deviceTouchId ?: return // 没见过 down 的 move/up（跨窗口手势）直接丢

        // 采样过密没有信息量，只会把 SSE 塞满：手指静止时 MotionEvent 照样按触摸采样率来。
        // 2dp 与两端已定稿的轨迹最小位移一致。began/ended 无条件发，否则短按会整笔消失。
        if (phase == "moved") {
            val last = lastSentDp
            if (last != null && abs(xDp - last.first) < 2f && abs(yDp - last.second) < 2f) return
        }
        lastSentDp = xDp to yDp

        onDeviceTouch(
            JSONObject()
                .put("touchId", id)
                .put("phase", phase)
                .put("x", xDp.toDouble())
                .put("y", yDp.toDouble())
                .put("t", event.eventTime)
        )

        if (phase == "ended" || phase == "cancelled") {
            deviceTouchId = null
            lastSentDp = null
        }
    }

    // endregion

    // region Gesture detection (续)

    private inner class GestureListener : GestureDetector.SimpleOnGestureListener() {
        override fun onSingleTapUp(e: MotionEvent): Boolean {
            emitTap(e.x, e.y)
            return false
        }

        override fun onLongPress(e: MotionEvent) {
            emitLongPress(e.x, e.y)
        }

        override fun onDoubleTap(e: MotionEvent): Boolean {
            emitDoubleTap(e.x, e.y)
            return false
        }
    }

    // endregion

    // region Event emission

    private fun emitTap(x: Float, y: Float) {
        emit("tap", x, y)
    }

    private fun emitDoubleTap(x: Float, y: Float) {
        emit("doubleTap", x, y)
    }

    private fun emitLongPress(x: Float, y: Float) {
        emit("longPress", x, y)
    }

    private fun emitSwipe(fromX: Float, fromY: Float, direction: String, distance: Float) {
        val density = hostDensity()
        val hitView = hitTestView(fromX, fromY)
        val payload = JSONObject().apply {
            put("kind", "swipe")
            put("timestamp", System.currentTimeMillis())
            put("point", JSONObject().put("x", fromX / density).put("y", fromY / density))
            put("direction", direction)
            put("distance", distance / density)
            consumeInputCommandId()?.let { put("inputCommandId", it) }
            hitView?.let { put("hitView", it) }
        }
        onInteraction(payload)
    }

    private fun emit(kind: String, x: Float, y: Float) {
        val density = hostDensity()
        val hitView = hitTestView(x, y)
        val payload = JSONObject().apply {
            put("kind", kind)
            put("timestamp", System.currentTimeMillis())
            put("point", JSONObject().put("x", x / density).put("y", y / density))
            consumeInputCommandId()?.let { put("inputCommandId", it) }
            hitView?.let { put("hitView", it) }
        }
        onInteraction(payload)
    }

    // endregion

    // region Text input observation

    private fun installTextWatchers(root: View) {
        if (root is EditText) {
            val watcher = object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(s: Editable?) {
                    debounceTextInput(s?.toString() ?: "")
                }
            }
            root.addTextChangedListener(watcher)
            textWatchers[root] = watcher
        }
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) {
                installTextWatchers(root.getChildAt(i))
            }
        }
    }

    private fun removeTextWatchers() {
        for ((editText, watcher) in textWatchers) {
            editText.removeTextChangedListener(watcher)
        }
        textWatchers.clear()
        textDebounceRunnable?.let { handler.removeCallbacks(it) }
        textDebounceRunnable = null
    }

    private fun debounceTextInput(text: String) {
        textDebounceRunnable?.let { handler.removeCallbacks(it) }
        val runnable = Runnable {
            val payload = JSONObject().apply {
                put("kind", "textInput")
                put("timestamp", System.currentTimeMillis())
                put("text", text)
                consumeInputCommandId()?.let { put("inputCommandId", it) }
            }
            onInteraction(payload)
        }
        textDebounceRunnable = runnable
        handler.postDelayed(runnable, 300)
    }

    // endregion

    // region Hit test

    private fun hitTestView(x: Float, y: Float): JSONObject? {
        val decorView = wrappedWindow?.decorView ?: return null
        val view = findTopmostViewAt(decorView, x, y) ?: return null
        val density = hostDensity()
        val location = IntArray(2)
        view.getLocationOnScreen(location)

        return JSONObject().apply {
            put("runtimeId", "@android-${System.identityHashCode(view)}")
            put("className", view.javaClass.name)
            resourceEntryName(view)?.let { put("accessibilityId", it) }
            view.contentDescription?.let { put("accessibilityLabel", it.toString()) }
            val text = when (view) {
                is TextView -> view.text?.toString()
                else -> null
            }
            text?.let { put("text", it) }
            put("frame", JSONObject().apply {
                put("x", location[0] / density)
                put("y", location[1] / density)
                put("w", view.width / density)
                put("h", view.height / density)
            })
        }
    }

    private fun findTopmostViewAt(root: View, x: Float, y: Float): View? {
        if (root is ViewGroup) {
            for (i in root.childCount - 1 downTo 0) {
                val child = root.getChildAt(i)
                if (child.visibility != View.VISIBLE) continue
                val loc = IntArray(2)
                child.getLocationOnScreen(loc)
                if (x >= loc[0] && x < loc[0] + child.width &&
                    y >= loc[1] && y < loc[1] + child.height) {
                    return findTopmostViewAt(child, x, y) ?: child
                }
            }
        }
        return if (root is ViewGroup) null else root
    }

    private fun resourceEntryName(view: View): String? {
        if (view.id == View.NO_ID) return null
        return try {
            view.resources.getResourceEntryName(view.id)
        } catch (_: Exception) {
            null
        }
    }

    private fun consumeInputCommandId(): String? {
        val id = pendingInputCommandId
        pendingInputCommandId = null
        return id
    }

    // endregion
}
