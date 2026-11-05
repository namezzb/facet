package com.facet.sdk

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.SurfaceView
import android.view.TextureView
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.Checkable
import android.widget.EditText
import android.widget.HorizontalScrollView
import android.widget.ScrollView
import android.widget.TextView
import com.facet.sdk.transport.DisplayItem
import com.facet.sdk.transport.GetScreenshotResult
import com.facet.sdk.transport.GetDeviceInfoResult
import com.facet.sdk.transport.HitFramePayload
import com.facet.sdk.transport.HierarchyAppInfo
import com.facet.sdk.transport.HierarchySnapshotResult
import com.facet.sdk.transport.InputCommandResult
import com.facet.sdk.transport.InputMismatch
import com.facet.sdk.transport.FlutterDebugInfo
import com.facet.sdk.transport.MessageCodec
import com.facet.sdk.transport.RectPayload
import com.facet.sdk.transport.RuntimeNodeIdentity
import com.facet.sdk.transport.StartLiveViewResult
import com.facet.sdk.transport.StopLiveViewResult
import com.facet.sdk.transport.WebSocketFrameCodec
import com.facet.sdk.paint.AndroidPaintCollector
import com.facet.sdk.paint.solidBackgroundColor
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.InputStreamReader
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.CancellationException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.Future
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.hypot
import kotlin.math.roundToInt
import android.util.Base64 as AndroidBase64

internal fun devicePluginInvokeResultValue(result: JSONObject): Any =
    result.opt("data") ?: result.opt("result") ?: result

internal data class ViewTextSemantics(
    val text: String?,
    val accessibilityLabel: String?,
)

private sealed class HierarchyCaptureOutcome {
    data class Success(val result: HierarchySnapshotResult) : HierarchyCaptureOutcome()
    data class Failure(
        val code: String,
        val message: String,
        val stage: String,
        val elapsedMs: Long,
    ) : HierarchyCaptureOutcome()
}

private sealed class MainThreadCaptureResult<out T> {
    data class Success<T>(val value: T, val queueWaitMs: Long, val elapsedMs: Long) : MainThreadCaptureResult<T>()
    data class Failure(val stage: String, val error: Throwable? = null) : MainThreadCaptureResult<Nothing>()
}

/**
 * tap 派发策略的解析（planning/301 §9.6）。未知值按 `AUTO` —— 拒收会把一个可以正常
 * 执行的 tap 变成硬失败，而这个字段的意义只是"怎么点"，不是"能不能点"。
 */
/**
 * 键名 → Android keycode。**清单必须与 protocol 的 `INPUT_KEY_NAMES` 一一对应**
 * （`packages/protocol/src/types.ts`）——两边各写一份、谁也不校验谁，是这块出过两次错的地方：
 * SDK 曾接了协议里没有的 `dpadCenter`（传过来会被 server 用 `E_INPUT_BAD_COMMAND` 挡掉，
 * 那条分支永远走不到），又漏接了协议里有的 `menu`（传过来只会静默 return false）。
 *
 * 方向键**不在这里**：它们不是"发个 keycode"就完事，要复刻 ViewRootImpl 的焦点移动语义，
 * 见 `dispatchDirectionKey`。
 */
internal fun keyCodeForName(name: String): Int? = when (name) {
    "backspace" -> KeyEvent.KEYCODE_DEL
    "enter" -> KeyEvent.KEYCODE_ENTER
    "tab" -> KeyEvent.KEYCODE_TAB
    "escape", "back" -> KeyEvent.KEYCODE_BACK
    "home" -> KeyEvent.KEYCODE_HOME
    "recent" -> KeyEvent.KEYCODE_APP_SWITCH
    // TV 确认键。CENTER 沿焦点链命中 focused view 的 onKeyDown —— TV 焦点容器
    // （如 Raptor DownClickLinearLayout）的 down-click 是按键来源设计放行的路径，
    // 不受 touchless 窗口 performClick 门控影响（301 §9.10 真机实测）。
    "ok" -> KeyEvent.KEYCODE_DPAD_CENTER
    "menu" -> KeyEvent.KEYCODE_MENU
    else -> null
}

/**
 * focusNavigate 的总时间预算：每步按 3.2s（主线程 3s + settle）算，封顶 25s——留出余量，
 * 让端上在 core RPC / gateway 上游的 30s 之前自己收口（306 §8 Q5）。
 */
internal fun focusNavigateBudgetMs(maxSteps: Int): Long = minOf(maxSteps.coerceAtLeast(1) * 3_200L, 25_000L)

internal fun parseTapStrategy(raw: String?): WebSocketServer.TapStrategy = when (raw?.lowercase()) {
    "coordinate" -> WebSocketServer.TapStrategy.COORDINATE
    "semantic" -> WebSocketServer.TapStrategy.SEMANTIC
    else -> WebSocketServer.TapStrategy.AUTO
}

/** Use the focused editor's IME contract for native, WebView and Flutter text clients. */
internal fun focusedInputConnection(root: View, editorInfo: EditorInfo): InputConnection? {
    val editor = root.findFocus() ?: return null
    if (!editor.isEnabled) return null
    // FlutterView provides an InputConnection without overriding View.onCheckIsTextEditor().
    // The actual connection, not that optional hint, is the authority for text dispatch.
    return editor.onCreateInputConnection(editorInfo)
}

internal fun commitEditorText(connection: InputConnection?, text: String): Boolean {
    if (connection == null) return false
    connection.beginBatchEdit()
    return try {
        connection.commitText(text, 1)
    } finally {
        connection.endBatchEdit()
    }
}

/**
 * 要不要走 `performClick()`（planning/301 §9.6）。
 *
 * `AUTO` 对输入框走触摸，让平台处理聚焦、光标和软键盘；普通可点目标走语义点击。
 * `COORDINATE` 恒走坐标（TV 上那种 `performClick()` 返回 true 却什么都不做的按钮要用它）。
 * `SEMANTIC` 恒走语义点击 —— 目标不可点时**不退回坐标**，让它失败：
 * 显式点名了却悄悄换一种点法，正是本节要消灭的那类行为。
 */
internal fun shouldUseSemanticClick(
    strategy: WebSocketServer.TapStrategy,
    targetEnabled: Boolean,
    targetClickable: Boolean,
    targetIsTextEditor: Boolean = false,
): Boolean = when (strategy) {
    WebSocketServer.TapStrategy.COORDINATE -> false
    WebSocketServer.TapStrategy.SEMANTIC -> true
    WebSocketServer.TapStrategy.AUTO -> targetEnabled && targetClickable && !targetIsTextEditor
}

internal fun separateViewTextSemantics(
    text: CharSequence?,
    contentDescription: CharSequence?,
): ViewTextSemantics = ViewTextSemantics(
    text = text?.toString()?.takeIf { it.isNotEmpty() },
    accessibilityLabel = contentDescription?.toString()?.takeIf { it.isNotEmpty() },
)

class WebSocketServer(
    private val context: Context,
    private val configuration: FacetConfiguration,
) {
    private val eventSenderOwner = "websocket-server:${System.identityHashCode(this)}"
    private val screenCaptureBypassConnectionSource =
        "local-websocket:${System.identityHashCode(this)}"
    private data class StreamingTouchState(val downTime: Long)
    private data class WindowRootSnapshot(
        val root: View,
        val level: Float,
        val representedAsKeyWindow: Boolean,
    )

    /** stop() 后永久为 true —— 与协程 scope 一旦取消便不可复活的语义一致。 */
    @Volatile private var stopped = false
    private var acceptorThread: Thread? = null
    /**
     * 客户端处理线程池。有上界，替代原先共享的 Dispatchers.IO，避免与宿主互相饥饿。
     * 核心线程数 0，空闲时不驻留线程，所以只当协议 handler 用、从不 start() 的实例零开销。
     */
    private val clientPool = ThreadPoolExecutor(
        0,
        MAX_CLIENT_THREADS,
        CLIENT_THREAD_KEEPALIVE_SECONDS,
        TimeUnit.SECONDS,
        SynchronousQueue(),
    ) { runnable -> Thread(runnable, "facet-client").apply { isDaemon = true } }
    /** 阻塞式 socket 读不响应 interrupt，stop() 必须显式 close 才能让处理线程退出。 */
    private val activeClients = java.util.Collections.synchronizedSet(mutableSetOf<Socket>())
    // acceptor 线程写，主线程在 suspend / resume 里读：恢复跳不跳过全看这一读
    @Volatile private var serverSocket: ServerSocket? = null
    private val selectHighlightOverlays = mutableMapOf<Int, View>()
    private val streamingTouches = mutableMapOf<String, StreamingTouchState>()
    private var timestampOverlayView: TimestampOverlayView? = null
    private val timestampHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val activeOutputs = java.util.Collections.synchronizedList(mutableListOf<java.io.OutputStream>())
    /** 事件推送的写线程。单线程 = 不阻塞调用方，且保序（见 broadcastEvent 注释）。 */
    private val broadcastExecutor = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
        Thread(r, "facet-broadcast").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingConnectToast: Runnable? = null
    private var pendingDisconnectToast: Runnable? = null
    private val liveViewLifecycleLock = Any()
    @Volatile private var h264Cleanup: Future<*>? = null
    private companion object {
        const val TOAST_DEBOUNCE_MS = 2000L
        /** 两步焦点导航之间留给滚动/动画的时间。**睡在 ws 线程上**，主线程这期间是空的。 */
        const val FOCUS_SETTLE_MS = 150L
        /**
         * 竖直优先的阈值（dp）。TV 页面是横向 band 堆叠，跨 band 必须先走上下，
         * 否则会沿着当前行一路横移。取 100dp 是因为实测页面里相邻 band 的中心间距
         * 都大于它（帧享首页：内容行 180dp 高、Tab 行 80dp 高）；小于阈值时落到
         * 下面 `|dy| vs |dx|` 的兜底比较，不会卡住。
         */
        const val NAV_VERTICAL_BAND_DP = 100f
        const val H264_CLEANUP_TIMEOUT_MS = 5_000L
        /** 并发客户端连接上限。超出的连接直接拒绝并关闭，好过无上界地起线程。 */
        const val MAX_CLIENT_THREADS = 16
        const val CLIENT_THREAD_KEEPALIVE_SECONDS = 60L
        // 软键盘合成节点的固定 oid(负数,避开 identityHashCode 常见正值域,防撞号)。
        const val KEYBOARD_SYNTHETIC_OID = -987654321
    }
    internal var interactionMonitor: InteractionMonitor? = null
    internal var eventSink: ((eventName: String, data: JSONObject) -> Unit)? = null
    internal var binarySink: ((ByteArray) -> Unit)? = null
    @Volatile private var jpegLiveViewSession: JpegLiveViewSession? = null
    @Volatile private var h264LiveViewSession: LiveViewSession? = null
    // 内建缺省在 TouchVisualizerPolicy.kt 单点定义（默认 off = 设备端不画）。
    private var touchVisualizerConfig: JSONObject = defaultTouchVisualizerConfig()

    fun start() {
        if (stopped) {
            ServerLifecycleEvents.startSkipped("stopped")
            return
        }
        DevicePluginRuntime.registerEventSender(eventSenderOwner) { eventName, payload ->
            broadcastEvent(eventName, payload)
        }
        // 188 §4.4 L1：失活信号要推给宿主机，覆盖没有命令流的空窗期。
        AlertSignalEmitter.eventSender = { eventName, payload -> broadcastEvent(eventName, payload) }
        // resumeFromBackground() 会重入 start()，此时老 acceptor 可能还在退出途中
        // （suspendForBackground 刚关掉 socket，它还没从 accept() 里 unwind 出来）。
        // 这里不能因为"老线程还活着"就跳过启动 —— 那会让服务再也起不来。
        // 先关掉遗留 socket 逼任何仍在运行的 acceptor 退出，再无条件起新的。
        closeQuietly(serverSocket)
        serverSocket = null
        acceptorThread = Thread(::runAcceptLoop, "facet-acceptor")
            .apply { isDaemon = true }
            .also { it.start() }
    }

    private fun runAcceptLoop() {
        val socket = try {
            bindFirstAvailable()
        } catch (error: Exception) {
            Log.e("FacetSDK", "WebSocket server could not bind ${configuration.portStart}-${configuration.portEnd}", error)
            ServerLifecycleEvents.bindFailed(configuration.portStart, configuration.portEnd, error)
            return
        }
        var exitError: Exception? = null
        try {
            serverSocket = socket
            Log.i("FacetSDK", "WebSocket server listening on ${socket.localPort}")
            ServerLifecycleEvents.listening(socket.localPort)
            // suspendForBackground() 关掉 socket 后 accept() 抛异常退出循环，与原协程实现一致。
            while (!stopped && !socket.isClosed) {
                val client = socket.accept()
                if (stopped) {
                    closeQuietly(client)
                    break
                }
                try {
                    clientPool.execute { handleClient(client) }
                } catch (error: RejectedExecutionException) {
                    Log.w("FacetSDK", "Client rejected, at capacity ($MAX_CLIENT_THREADS)", error)
                    closeQuietly(client)
                }
            }
        } catch (error: Exception) {
            exitError = error
            if (!stopped) {
                Log.e("FacetSDK", "WebSocket server stopped", error)
            }
        }
        ServerLifecycleEvents.acceptLoopExited(socket.localPort, stopped, socket.isClosed, exitError)
    }

    fun stop() {
        stopped = true
        Facet.reportScreenCaptureBypassConnection(screenCaptureBypassConnectionSource, false)
        stopLiveViewSession()
        runOnMain(Unit) { clearStreamingTouchTrails() }
        DevicePluginRuntime.unregisterEventSender(eventSenderOwner)
        AlertSignalEmitter.eventSender = null
        // close 之后的每一步都必须跑到，否则线程泄漏，所以这里不能让异常逃出去。
        closeQuietly(serverSocket)
        serverSocket = null
        // 阻塞在 read 上的处理线程收不到 interrupt，只有 close socket 能把它们放出来。
        for (client in activeClients.toList()) {
            closeQuietly(client)
        }
        activeClients.clear()
        clientPool.shutdownNow()
        acceptorThread = null
    }

    private fun closeQuietly(closeable: java.io.Closeable?) {
        try {
            closeable?.close()
        } catch (error: Exception) {
            Log.d("FacetSDK", "Ignoring close failure: ${error.message}")
        }
    }

    fun suspendForBackground() {
        Log.i("FacetSDK", "Suspending server for background")
        ServerLifecycleEvents.suspended(serverSocket?.localPort)
        stopLiveViewSession()
        runOnMain(Unit) { clearStreamingTouchTrails() }
        serverSocket?.close()
        serverSocket = null
    }

    fun resumeFromBackground() {
        val current = serverSocket
        if (current != null) {
            ServerLifecycleEvents.resume(starting = false, port = current.localPort, socketClosed = current.isClosed)
            return
        }
        Log.i("FacetSDK", "Resuming server from background")
        ServerLifecycleEvents.resume(starting = true, port = null, socketClosed = null)
        start()
    }

    private fun bindFirstAvailable(): ServerSocket {
        var lastError: Exception? = null
        for (port in configuration.portStart..configuration.portEnd) {
            try {
                return ServerSocket(port)
            } catch (error: Exception) {
                lastError = error
            }
        }
        throw lastError ?: IllegalStateException("no Facet SDK port available")
    }

    private fun handleClient(socket: Socket) {
        activeClients.add(socket)
        try {
            socket.use {
                performHandshake(it)
                val input = it.getInputStream()
                val output = it.getOutputStream()
                val firstConnection = synchronized(activeOutputs) {
                    val wasEmpty = activeOutputs.isEmpty()
                    activeOutputs.add(output)
                    wasEmpty
                }
                if (firstConnection) {
                    Facet.reportScreenCaptureBypassConnection(screenCaptureBypassConnectionSource, true)
                    pendingDisconnectToast?.let { mainHandler.removeCallbacks(it) }
                    pendingDisconnectToast = null
                    if (pendingConnectToast == null) {
                        val toast = Runnable {
                            pendingConnectToast = null
                            if (synchronized(activeOutputs) { activeOutputs.isNotEmpty() }) {
                                ConnectionToast.show(context, connected = true, mode = ConnectionToast.Mode.LOCAL)
                            }
                        }
                        pendingConnectToast = toast
                        mainHandler.postDelayed(toast, TOAST_DEBOUNCE_MS)
                    }
                }
                try {
                    while (!it.isClosed) {
                        val frame = WebSocketFrameCodec.read(input) ?: break
                        if (frame.opcode == 0x8) break // close frame
                        if (frame.opcode != 0x1) continue
                        handleText(frame.text) { messages ->
                            enqueueWebSocketResponses(broadcastExecutor, output, messages) { closeQuietly(socket) }
                        }
                    }
                } finally {
                    val noConnections = synchronized(activeOutputs) {
                        activeOutputs.remove(output)
                        activeOutputs.isEmpty()
                    }
                    if (noConnections) {
                        Facet.reportScreenCaptureBypassConnection(screenCaptureBypassConnectionSource, false)
                        pendingConnectToast?.let { mainHandler.removeCallbacks(it) }
                        pendingConnectToast = null
                        if (pendingDisconnectToast == null) {
                            val toast = Runnable {
                                pendingDisconnectToast = null
                                if (synchronized(activeOutputs) { activeOutputs.isEmpty() }) {
                                    ConnectionToast.show(context, connected = false, mode = ConnectionToast.Mode.LOCAL)
                                }
                            }
                            pendingDisconnectToast = toast
                            mainHandler.postDelayed(toast, TOAST_DEBOUNCE_MS)
                        }
                    }
                }
            }
        } catch (error: Exception) {
            Log.w("FacetSDK", "WebSocket client disconnected", error)
        } finally {
            activeClients.remove(socket)
        }
    }

    internal fun sendLiveViewEvent(eventName: String, data: JSONObject) {
        eventSink?.invoke(eventName, data) ?: broadcastEvent(eventName, data)
    }

    internal fun sendLiveViewBinary(data: ByteArray) {
        binarySink?.invoke(data) ?: broadcastBinary(data)
    }

    private fun stopLiveViewSession(): Int = synchronized(liveViewLifecycleLock) {
        val jpegFrames = jpegLiveViewSession?.stop() ?: 0
        jpegLiveViewSession = null

        val h264Result = h264LiveViewSession?.stop()
        h264LiveViewSession = null
        if (h264Result?.cleanup != null) {
            h264Cleanup = h264Result.cleanup
        } else if (h264Cleanup?.isDone == true) {
            h264Cleanup = null
        }

        jpegFrames + (h264Result?.framesSent ?: 0)
    }

    private fun awaitPreviousH264Cleanup(): Boolean {
        val cleanup = h264Cleanup ?: return true
        return try {
            cleanup.get(H264_CLEANUP_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            if (h264Cleanup === cleanup) {
                h264Cleanup = null
            }
            true
        } catch (error: InterruptedException) {
            Thread.currentThread().interrupt()
            Log.w("FacetSDK", "Interrupted while waiting for previous H.264 cleanup", error)
            false
        } catch (error: TimeoutException) {
            Log.e("FacetSDK", "Timed out waiting for previous H.264 cleanup", error)
            false
        } catch (error: ExecutionException) {
            Log.e("FacetSDK", "Previous H.264 cleanup failed", error.cause ?: error)
            false
        }
    }

    private fun broadcastBinary(data: ByteArray) {
        val frame = WebSocketFrameCodec.binary(data)
        synchronized(activeOutputs) {
            for (output in activeOutputs) {
                try {
                    synchronized(output) {
                        output.write(frame)
                        output.flush()
                    }
                } catch (_: Exception) {
                    // client disconnected, will be cleaned up
                }
            }
        }
    }

    /**
     * 推事件给所有连进来的客户端。
     *
     * **必须挪到后台线程**：这里是 socket 写，主线程调用会抛
     * `NetworkOnMainThreadException`，而下面那个 `catch` 会把它一并吞掉 ——
     * 于是调用方看到的是「发了」，客户端一条都收不到，两边日志都正常。
     * 物理触点（`dispatchTouchEvent` → deviceTouch）天然在主线程，正是这么撞上的；
     * 既有的 `userInteraction` 从 GestureListener 发出，同样一直在主线程上静默失败。
     *
     * 用单线程 executor 而不是每次开线程：既不阻塞调用方，又保证 began/moved/ended
     * 的先后顺序不乱 —— 触点流乱序会让轨迹画成锯齿。
     */
    internal fun broadcastEvent(eventName: String, data: JSONObject) {
        val message = MessageCodec.encodeEvent(eventName, data)
        val frame = WebSocketFrameCodec.text(message)
        broadcastExecutor.execute { writeFrameToAllOutputs(frame) }
    }

    private fun writeFrameToAllOutputs(frame: ByteArray) {
        synchronized(activeOutputs) {
            for (output in activeOutputs) {
                try {
                    synchronized(output) {
                        output.write(frame)
                        output.flush()
                    }
                } catch (_: Exception) {
                    // client disconnected, will be cleaned up
                }
            }
        }
    }

    internal fun handleText(text: String, sendResponses: (List<String>) -> Unit) {
        try {
            val request = MessageCodec.decodeRequest(text)
            if (request.type != "request") {
                sendResponses(listOf(MessageCodec.encodeError(request.tag, "E_BAD_MESSAGE", "expected request")))
                return
            }

            // 188 §4.5 L2 — 请求闸门：会被弹层干扰的方法执行前先处置一次。
            // 与 iOS SDK / device plane 同语义；规则集为空时短路，不遍历视图树。
            if (AppAlertWatcher.shouldGate(request.method)) {
                runOnMain(Unit) {
                    // 闸门是进程内自发的，只有本端知道 —— server 无从判断，所以自报。
                    AppAlertWatcher.handleIfNeeded("gate") { ActivityTracker.currentActivity()?.window?.decorView }
                }
            }

            if (request.method == "getHierarchySnapshot") {
                makeHierarchySnapshotAsync(request.params) { outcome ->
                    val response = when (outcome) {
                        is HierarchyCaptureOutcome.Success -> MessageCodec.encodeResponse(
                            request.tag,
                            MessageCodec.hierarchySnapshotResultJson(outcome.result),
                        )
                        is HierarchyCaptureOutcome.Failure -> MessageCodec.encodeError(
                            request.tag,
                            outcome.code,
                            outcome.message,
                            JSONObject()
                                .put("stage", outcome.stage)
                                .put("elapsedMs", outcome.elapsedMs),
                        )
                    }
                    sendResponses(listOf(response))
                }
                return
            }

            if (request.method == "getViewScreenshots") {
                val source = resolveSource(request.params)
                val collector = source?.let { src -> screenshotOids(request.params).mapNotNull { CollectorRegistry.collectorForSource(src, it) }.firstOrNull()
                    ?: CollectorRegistry.collectorForSource(src) }
                if (collector != null) {
                    handleFlutterDispatch(request.method, request.tag, request.params, collector, sendResponses)
                    return
                }
                if (source != null) {
                    sendResponses(listOf(MessageCodec.encodeError(request.tag, "E_COLLECTOR_NODE_UNAVAILABLE", "framework node is unavailable; capture again")))
                    return
                }
                sendResponses(handleGetViewScreenshotsMessages(request.tag, request.params))
                return
            }

            if (request.method == "getViewDetail" || request.method == "selectView" || request.method == "getScreenshot" || request.method == "hitTestAndHighlightAtPoint") {
                val source = resolveSource(request.params)
                if (source != null && request.method != "hitTestAndHighlightAtPoint") {
                    val collector = CollectorRegistry.collectorForSource(source, selectOid(request.params))
                    if (collector != null) {
                        handleFlutterDispatch(request.method, request.tag, request.params, collector, sendResponses)
                        return
                    }
                    sendResponses(listOf(MessageCodec.encodeError(request.tag, "E_COLLECTOR_NODE_UNAVAILABLE", "framework node is unavailable; capture again")))
                    return
                }
                // 泛化的 point 路由(planning/172 §4.8 / 190):无 source 的点命中也按命中视图
                // 找认领它的 collector(WebView/Flutter 等),命中则走 collector hitTest。
                if (request.method == "hitTestAndHighlightAtPoint") {
                    val collector = collectorAtPoint(request.params)
                    if (collector != null && collector.capabilities().contains("hitTest")) {
                        handleFlutterDispatch(request.method, request.tag, request.params, collector, sendResponses)
                        return
                    }
                }
            }

            sendResponses(listOf(when (request.method) {
                "getDeviceInfo" -> MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.getDeviceInfoResultJson(makeDeviceInfo()),
                )
                "getScreenshot" -> MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.getScreenshotResultJson(makeScreenshot()),
                )
                "getViewDetail" -> MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.viewDetailResultJson(handleGetViewDetail(request.params)),
                )
                "focusNavigate" -> MessageCodec.encodeResponse(
                    request.tag,
                    handleFocusNavigate(request.params),
                )
                "rawCommand" -> {
                    val response = handleRawCommand(request.params)
                    EventStore.record("facet.rawCommand", mapOf(
                        "command" to response.optString("command"),
                        "contentType" to response.optString("contentType"),
                    ))
                    MessageCodec.encodeResponse(request.tag, response)
                }
                "inputCommand" -> {
                    val cmdId = request.params?.optJSONObject("command")
                        ?.optString("inputCommandId")
                        ?.takeIf { it.isNotBlank() }
                    interactionMonitor?.setPendingInputCommandId(cmdId)
                    MessageCodec.encodeResponse(
                        request.tag,
                        MessageCodec.inputCommandResultJson(handleInputCommand(request.params)),
                    )
                }
                "selectView" -> MessageCodec.encodeResponse(
                    request.tag,
                    handleSelectView(request.params),
                )
                "setTouchVisualizer" -> MessageCodec.encodeResponse(
                    request.tag,
                    handleSetTouchVisualizer(request.params),
                )
                // 只画不注入（planning/243 §4.5）：输入走了设备面（scrcpy）时 SDK 看不到
                // 那一笔，server 于是另发这一条，让设备端触点不再依赖「输入恰好走 SDK 腿」。
                "drawTouchVisualizer" -> MessageCodec.encodeResponse(
                    request.tag,
                    handleDrawTouchVisualizer(request.params),
                )
                // 注入前的「别把接下来这几下当人手」招呼，见 InteractionMonitor.muteDeviceTouch。
                "setDeviceTouchMute" -> MessageCodec.encodeResponse(
                    request.tag,
                    JSONObject().put("ok", true).also {
                        interactionMonitor?.muteDeviceTouch(request.params?.optLong("durationMs") ?: 0L)
                    },
                )
                "startLiveView" -> MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.startLiveViewResultJson(makeStartLiveViewResult(request.params)),
                )
                "stopLiveView" -> MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.stopLiveViewResultJson(makeStopLiveViewResult(request.params)),
                )
                "updateLiveView" -> MessageCodec.encodeResponse(
                    request.tag,
                    handleUpdateLiveView(request.params),
                )
                "requestKeyframe" -> {
                    h264LiveViewSession?.requestKeyframe()
                    MessageCodec.encodeResponse(
                        request.tag,
                        JSONObject().put("ok", true),
                    )
                }
                "getEvents" -> MessageCodec.encodeResponse(
                    request.tag,
                    MessageCodec.eventsResultJson(EventStore.list(request.params?.optString("sinceEventId")?.takeIf { it.isNotEmpty() })),
                )
                "getAlertWatcher" -> MessageCodec.encodeResponse(
                    request.tag,
                    AppAlertWatcher.statePayload(),
                )
                "handleAlertWatcher" -> {
                    // 188 —— 「现在就扫一遍」，给启动前清场用。与闸门共用同一套判别；
                    // View 操作必须在主线程，所以复用 runOnMain（阻塞式，语义同闸门）。
                    // trigger 由发起方（server）随请求给：设备只知道「扫一遍」，
                    // 是清场还是信号确认只有调用方清楚。存进记录，lastHandled 才看得到。
                    val trigger = request.params?.optString("trigger")?.takeIf { it.isNotEmpty() }
                    val handled = runOnMain(emptyList<AppAlertHandledRecord>()) {
                        AppAlertWatcher.handleIfNeeded(trigger) { ActivityTracker.currentActivity()?.window?.decorView }
                    }
                    MessageCodec.encodeResponse(
                        request.tag,
                        JSONObject().put("handled", JSONArray(handled.map { it.toJson() })),
                    )
                }
                "setAlertWatcher" -> {
                    val raw = request.params?.optJSONObject("config") ?: request.params ?: JSONObject()
                    try {
                        AppAlertWatcher.update(AppAlertWatcherConfig.parse(raw))
                        MessageCodec.encodeResponse(request.tag, AppAlertWatcher.statePayload())
                    } catch (e: WatcherSelectorException) {
                        // 规则非法必须报出来；静默接受会让调用方以为规则生效而实际没有。
                        MessageCodec.encodeError(request.tag, e.code, e.message)
                    }
                }
                "getPopupShield" -> MessageCodec.encodeResponse(
                    request.tag,
                    popupShieldResponse(PopupShieldStore.get(context)),
                )
                "setPopupShield" -> MessageCodec.encodeResponse(
                    request.tag,
                    popupShieldResponse(handleSetPopupShield(request.params)),
                )
                "getWindowSecureBypass" -> MessageCodec.encodeResponse(
                    request.tag,
                    windowSecureBypassResponse(),
                )
                "setWindowSecureBypass" -> handleSetWindowSecureBypass(request.tag, request.params)
                "setDesignMode" -> handleSetDesignMode(request.tag, request.params)
                "hitTestAndHighlightAtPoint" -> MessageCodec.encodeResponse(
                    request.tag,
                    handleHitTestAndHighlightAtPoint(request.params),
                )
                "devicePluginListCapabilities" -> MessageCodec.encodeResponse(
                    request.tag,
                    DevicePluginRuntime.listCapabilities(),
                )
                "devicePluginInvoke" -> handleDevicePluginInvoke(request.tag, request.params)
                "devicePluginCancel" -> handleDevicePluginCancel(request.tag, request.params)
                "devicePluginSubscribe" -> handleDevicePluginSubscribe(request.tag, request.params)
                "devicePluginUnsubscribe" -> handleDevicePluginUnsubscribe(request.tag, request.params)
                else -> MessageCodec.encodeError(request.tag, "E_UNKNOWN_METHOD", "unknown method: ${request.method}")
            }))
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            sendResponses(listOf(MessageCodec.encodeError(0, "E_JSON_DECODE", error.message ?: "decode failed")))
        }
    }

    /** planning/215:point 路由的 collector 判定——命中视图沿 parent 链找认领它的 collector。 */
    private fun collectorAtPoint(params: JSONObject?): ViewTreeCollector? {
        val pointObj = params?.optJSONObject("point") ?: return null
        val x = pointObj.optDouble("x", Double.NaN)
        val y = pointObj.optDouble("y", Double.NaN)
        if (x.isNaN() || y.isNaN()) return null
        return runOnMain<ViewTreeCollector?>(defaultValue = null, timeoutMs = 1_000L) {
            val activity = ActivityTracker.currentActivity() ?: return@runOnMain null
            val roots = activeWindowRoots(activity)
            val rootView = topmostRootAt(roots, x.toFloat(), y.toFloat()) ?: activity.window.decorView
            val density = hostDensity()
            val stack = mutableListOf<JSONObject>()
            var v: View? = findViewAtPointRecursive(rootView, (x * density).toFloat(), (y * density).toFloat(), stack)
            while (v != null) {
                CollectorRegistry.collectorFor(v)?.let { return@runOnMain it }
                v = v.parent as? View
            }
            null
        }
    }

    private fun handleFlutterDispatch(
        method: String,
        tag: Int,
        params: JSONObject?,
        collector: ViewTreeCollector,
        sendResponses: (List<String>) -> Unit
    ) {
        val oid = selectOid(params)
        when (method) {
            "getViewDetail" -> {
                if (oid == null) {
                    sendResponses(listOf(MessageCodec.encodeResponse(tag, MessageCodec.viewDetailResultJson(null))))
                    return
                }
                collector.detail(oid) { detail ->
                    val item = if (detail != null) displayItemFromCollectorDetail(detail, oid, collector.source) else null
                    sendResponses(listOf(MessageCodec.encodeResponse(tag, MessageCodec.viewDetailResultJson(item))))
                }
            }
            "selectView" -> {
                if (oid == null) {
                    sendResponses(listOf(MessageCodec.encodeResponse(tag, JSONObject().put("ok", false).put("error", "oid required"))))
                    return
                }
                val durationMs = selectDurationMs(params)
                collector.highlight(oid, durationMs.toInt()) { ok ->
                    val result = JSONObject()
                        .put("ok", ok)
                        .apply {
                            if (ok) put("selected", JSONObject()
                                .put("runtimeId", params?.optString("runtimeId", "") ?: "")
                                .put("oid", oid)
                                .put("className", collector.source))
                            else put("error", "flutter highlight unavailable")
                        }
                    sendResponses(listOf(MessageCodec.encodeResponse(tag, result)))
                }
            }
            "getScreenshot" -> {
                if (oid == null) {
                    sendResponses(listOf(MessageCodec.encodeError(tag, "E_COLLECTOR_NODE_UNAVAILABLE", "framework screenshot requires a node oid")))
                    return
                }
                collector.screenshot(oid) { base64 ->
                    if (base64 != null) {
                        val result = GetScreenshotResult(base64 = base64, width = 0, height = 0, format = "png")
                        sendResponses(listOf(MessageCodec.encodeResponse(tag, MessageCodec.getScreenshotResultJson(result))))
                    } else {
                        sendResponses(listOf(MessageCodec.encodeError(tag, "E_COLLECTOR_SCREENSHOT_UNAVAILABLE", "framework node screenshot is unavailable")))
                    }
                }
            }
            "getViewScreenshots" -> {
                val oids = screenshotOids(params)
                val tasks = screenshotTasks(params)
                val results = mutableListOf<String>()
                results.add(MessageCodec.encodeResponse(tag, MessageCodec.getViewScreenshotsResultJson(oids.size * tasks.size)))
                var completed = 0
                val total = oids.size * tasks.size
                if (total == 0) {
                    sendResponses(results)
                    return
                }
                for (oidVal in oids) {
                    for (task in tasks) {
                        val completedScreenshot: (String?) -> Unit = { base64 ->
                            completed++
                            if (base64 != null) {
                                results.add(MessageCodec.encodeEvent("viewScreenshot",
                                    MessageCodec.viewScreenshotEventJson(oidVal, task, base64, 0, 0, results.size - 1, total)))
                            }
                            if (completed == total) {
                                sendResponses(results)
                            }
                        }
                        val owner = CollectorRegistry.collectorForSource(collector.source, oidVal)
                        if (owner != null) owner.screenshot(oidVal, completedScreenshot) else completedScreenshot(null)
                    }
                }
            }
            "hitTestAndHighlightAtPoint" -> {
                val nativeResult = handleHitTestAndHighlightAtPoint(params)
                val pointObj = params?.optJSONObject("point")
                val x = pointObj?.optDouble("x", Double.NaN) ?: Double.NaN
                val y = pointObj?.optDouble("y", Double.NaN) ?: Double.NaN
                if (x.isNaN() || y.isNaN()) {
                    sendResponses(listOf(MessageCodec.encodeResponse(tag, nativeResult)))
                    return
                }
                collector.hitTest(x, y) { collectorHit ->
                    if (collectorHit == null) {
                        sendResponses(listOf(MessageCodec.encodeResponse(tag, nativeResult)))
                        return@hitTest
                    }
                    @Suppress("UNCHECKED_CAST")
                    val entries = collectorHit["entries"] as? List<Map<String, Any?>> ?: emptyList()
                    val firstEntry = entries.firstOrNull()
                    if (firstEntry == null) {
                        sendResponses(listOf(MessageCodec.encodeResponse(tag, nativeResult)))
                        return@hitTest
                    }
                    fun entryClassName(entry: Map<String, Any?>): String? =
                        entry["className"] as? String
                            ?: entry["widgetType"] as? String
                            ?: entry["renderType"] as? String
                    val entryOid = (firstEntry["oid"] as? Number)?.toInt() ?: 0
                    val collectorTarget = JSONObject()
                        .put("className", entryClassName(firstEntry) ?: "CollectorNode")
                        .put("nativeOid", entryOid)
                        .put("source", collector.source)
                        .put("backendNodeId", entryOid.toString())
                        .apply { (firstEntry["text"] as? String)?.takeIf { it.isNotEmpty() }?.let { put("text", it) } }
                    val hitStack = org.json.JSONArray()
                    hitStack.put(collectorTarget)
                    for (entry in entries.drop(1)) {
                        val eOid = (entry["oid"] as? Number)?.toInt() ?: 0
                        hitStack.put(JSONObject()
                            .put("className", entryClassName(entry))
                            .put("nativeOid", eOid)
                            .put("source", collector.source)
                            .put("backendNodeId", eOid.toString())
                            .apply { (entry["text"] as? String)?.takeIf { it.isNotEmpty() }?.let { put("text", it) } })
                    }
                    val nativeStack = nativeResult.optJSONArray("hitStack")
                    if (nativeStack != null) {
                        for (i in 0 until nativeStack.length()) hitStack.put(nativeStack.get(i))
                    }
                    val result = JSONObject()
                        .put("ok", true)
                        .put("target", collectorTarget)
                        .put("hitStack", hitStack)
                        .put("highlighted", nativeResult.optBoolean("highlighted", false))
                    sendResponses(listOf(MessageCodec.encodeResponse(tag, result)))
                }
            }
        }
    }

    /**
     * Adapts a collector `detail` payload to a [DisplayItem]. Understands both the Flutter shape
     * (`widgetType`/`size`/`constraints`) and the generic collector shape
     * (`className`/`frame`/`text`/`webviewDebug`) — planning/172 §4.8 / 190.
     */
    private fun displayItemFromCollectorDetail(detail: Map<String, Any?>, oid: Int, source: String): DisplayItem {
        val className = detail["className"] as? String
            ?: detail["widgetType"] as? String
            ?: "CollectorNode"
        @Suppress("UNCHECKED_CAST")
        val frameMap = detail["frame"] as? Map<String, Any?>
        val frame = if (frameMap != null) {
            RectPayload(
                x = (frameMap["x"] as? Number)?.toDouble() ?: 0.0,
                y = (frameMap["y"] as? Number)?.toDouble() ?: 0.0,
                width = (frameMap["width"] as? Number)?.toDouble() ?: 0.0,
                height = (frameMap["height"] as? Number)?.toDouble() ?: 0.0,
            )
        } else {
            @Suppress("UNCHECKED_CAST")
            val sizeMap = detail["size"] as? Map<String, Any?>
            RectPayload(
                0.0, 0.0,
                (sizeMap?.get("width") as? Number)?.toDouble() ?: 0.0,
                (sizeMap?.get("height") as? Number)?.toDouble() ?: 0.0,
            )
        }
        @Suppress("UNCHECKED_CAST")
        val webviewDebug = (detail["webviewDebug"] as? Map<String, Any?>)
            ?.mapNotNull { (k, v) -> (v as? String)?.takeIf { it.isNotEmpty() }?.let { k to it } }
            ?.toMap()
            ?.takeIf { it.isNotEmpty() }
        return DisplayItem(
            cls = className, oid = oid,
            frame = frame, bounds = frame,
            alpha = 1f, isHidden = false,
            accessibilityIdentifier = null, accessibilityLabel = null,
            text = detail["text"] as? String,
            // collector 给的 detail 里没有交互状态，按未采集处理（314 §3.1）。
            click = null, longClick = null, enabled = null,
            selected = null, focused = null, scrollable = null,
            scrollDirection = null, backgroundColor = null, cornerRadius = null,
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
            source = source, virtual = true,
            flutterDebug = if (source == "flutter") FlutterDebugInfo(
                widgetType = className,
                renderObjectType = detail["renderObjectType"] as? String,
                constraints = detail["constraints"] as? String,
            ) else null,
            webviewDebug = webviewDebug,
            subitems = emptyList(),
        )
    }

    private fun makeStartLiveViewResult(params: JSONObject?): StartLiveViewResult =
        synchronized(liveViewLifecycleLock) {
            makeStartLiveViewResultLocked(params)
        }

    private fun makeStartLiveViewResultLocked(params: JSONObject?): StartLiveViewResult {
        val sessionId = UUID.randomUUID().toString()
        val captureMode = params?.optString("captureMode", "app-render") ?: "app-render"
        val codec = if (captureMode == "system-screen") "h264" else params?.optString("codec", "jpeg") ?: "jpeg"
        val fps = params?.optInt("fps", if (codec == "h264") 30 else 3) ?: 3
        val quality = params?.optInt("quality", 75) ?: 75
        val maxSize = params?.optInt("maxSize", 0) ?: 0
        val bitrate = params?.optInt("bitrate", 4_000_000) ?: 4_000_000
        val keyframeInterval = params?.optInt("keyframeInterval", 30) ?: 30
        val enableMediaProjection = captureMode == "system-screen"

        val overlayObj = params?.optJSONObject("overlay")
        val tsObj = overlayObj?.optJSONObject("timestamp")
        val tsEnabled = tsObj?.optBoolean("enabled", false) ?: false
        val tsPrecision = tsObj?.optString("precision", "ms") ?: "ms"
        removeTimestampOverlay()
        if (tsEnabled) {
            showTimestampOverlay(tsPrecision)
        }

        stopLiveViewSession()

        if (codec == "h264") {
            if (!awaitPreviousH264Cleanup()) {
                removeTimestampOverlay()
                EventStore.record("facet.liveView.startRejected", mapOf(
                    "sessionId" to sessionId,
                    "codec" to "h264",
                    "reason" to "previous-session-cleanup-timeout",
                ))
                return StartLiveViewResult(
                    ok = false,
                    sessionId = sessionId,
                    streamBackend = null,
                    codec = "h264",
                )
            }
            val session = LiveViewSession(
                fps = fps,
                bitrate = bitrate,
                keyframeInterval = keyframeInterval,
                maxSize = maxSize,
                enableMediaProjection = enableMediaProjection,
                sendBinary = { data -> sendLiveViewBinary(data) },
                sendState = { state -> sendLiveViewEvent("liveViewState", state) },
            )
            h264LiveViewSession = session
            val started = session.start(sessionId)
            if (!started) {
                h264LiveViewSession = null
                return makeJpegFallback(sessionId, fps.coerceAtMost(10), quality, maxSize)
            }
            EventStore.record("facet.liveView.started", mapOf(
                "sessionId" to sessionId,
                "streamBackend" to "android-view-draw",
                "codec" to "h264",
            ))
            return StartLiveViewResult(
                ok = true,
                sessionId = sessionId,
                streamBackend = "android-view-draw",
                codec = "h264",
                capabilities = listOf("hotMaxSize", "hotBitrate"),
            )
        }

        return makeJpegFallback(sessionId, fps, quality, maxSize)
    }

    private fun makeJpegFallback(sessionId: String, fps: Int, quality: Int, maxSize: Int): StartLiveViewResult {
        val session = JpegLiveViewSession(
            fps = fps,
            quality = quality,
            maxSize = maxSize,
            sendFrame = { frame -> sendLiveViewEvent("liveViewFrame", frame) },
            sendState = { state -> sendLiveViewEvent("liveViewState", state) },
        )
        jpegLiveViewSession = session
        session.start(sessionId)
        EventStore.record("facet.liveView.started", mapOf(
            "sessionId" to sessionId,
            "streamBackend" to "android-view-draw",
            "codec" to "jpeg",
        ))
        return StartLiveViewResult(
            ok = true,
            sessionId = sessionId,
            streamBackend = "android-view-draw",
            codec = "jpeg",
            capabilities = listOf("hotMaxSize"),
        )
    }

    private fun handleRawCommand(params: JSONObject?): JSONObject {
        return MessageCodec.rawCommandResultJson(params)
    }

    private fun makeStopLiveViewResult(params: JSONObject?): StopLiveViewResult =
        synchronized(liveViewLifecycleLock) {
            val sent = stopLiveViewSession()
            removeTimestampOverlay()
            EventStore.record("facet.liveView.stopped", jsonObjectToMap(params))
            StopLiveViewResult(ok = true, framesSent = sent)
        }

    private fun handleUpdateLiveView(params: JSONObject?): JSONObject =
        synchronized(liveViewLifecycleLock) {
            val ok = h264LiveViewSession?.update(
                fps = params?.optIntOrNull("fps"),
                maxSize = params?.optIntOrNull("maxSize"),
                bitrate = params?.optIntOrNull("bitrate"),
                captureMode = params?.optString("captureMode")?.takeIf { it == "app-render" || it == "system-screen" },
            ) ?: jpegLiveViewSession?.update(
                fps = params?.optIntOrNull("fps"),
                maxSize = params?.optIntOrNull("maxSize"),
                quality = params?.optIntOrNull("quality"),
            ) ?: false

            val overlayObj = params?.optJSONObject("overlay")
            if (overlayObj != null) {
                val tsObj = overlayObj.optJSONObject("timestamp")
                val tsEnabled = tsObj?.optBoolean("enabled", false) ?: false
                val tsPrecision = tsObj?.optString("precision", "ms") ?: "ms"
                removeTimestampOverlay()
                if (tsEnabled) {
                    showTimestampOverlay(tsPrecision)
                }
            }

            JSONObject().put("ok", ok)
        }

    private fun handleSetPopupShield(params: JSONObject?): JSONObject {
        val rawConfig = params?.optJSONObject("config") ?: params ?: JSONObject()
        val config = PopupShieldStore.set(context, rawConfig)
        EventStore.record("facet.popupShield.updated", jsonObjectToMap(config))
        return config
    }

    private fun windowSecureBypassResponse(): JSONObject =
        JSONObject()
            .put("ok", true)
            .put("enabled", Facet.windowSecureBypassEnabled())

    private fun handleSetWindowSecureBypass(tag: Int, params: JSONObject?): String {
        // 只认扁平 `enabled`，与 protocol 的 SetWindowSecureBypassPayload 一致；不收 `{config}`。
        val enabled = (params ?: JSONObject()).opt("enabled") as? Boolean
            ?: return MessageCodec.encodeError(
                tag,
                "E_WINDOW_SECURE_BYPASS_BAD_CONFIG",
                "params.enabled must be a boolean",
            )
        Facet.requestWindowSecureBypass(enabled)
        EventStore.record(
            "facet.windowSecureBypass.updated",
            mapOf("enabled" to enabled),
        )
        return MessageCodec.encodeResponse(tag, windowSecureBypassResponse())
    }

    /**
     * planning 315：每个 core 持有一份带期限的租约（holder = 那个 core），任何一份还在且有控制连接就开着；
     * 最后一条连接断开即关。
     */
    private fun handleSetDesignMode(tag: Int, params: JSONObject?): String {
        val p = params ?: JSONObject()
        val on = p.opt("on") as? Boolean
        val holder = p.opt("holder") as? String
        val ttlMs = (p.opt("ttlMs") as? Number)?.toLong()
        if (on == null || holder.isNullOrBlank() || ttlMs == null || ttlMs <= 0) {
            return MessageCodec.encodeError(tag, "E_DESIGN_MODE_BAD_PARAMS", "params need on (boolean), holder (string), ttlMs (> 0)")
        }
        val effective = DesignModeState.request(on, holder, ttlMs)
        EventStore.record("facet.designMode.updated", mapOf("requested" to on, "holder" to holder, "effective" to effective))
        return MessageCodec.encodeResponse(tag, JSONObject().put("on", effective))
    }

    private fun handleSetTouchVisualizer(params: JSONObject?): JSONObject {
        val config = params?.optJSONObject("config") ?: params ?: JSONObject()
        touchVisualizerConfig = config
        val enabled = config.optBoolean("enabled", true)
        val mode = config.optString("mode", TOUCH_VISUALIZER_DEFAULT_MODE)
        if (!touchVisualizerUsesDeviceOverlay(config)) {
            runOnMain(Unit) { clearStreamingTouchTrails() }
        }
        val response = JSONObject()
            .put("ok", true)
            .put("enabled", enabled)
            .put("mode", mode)
        EventStore.record("facet.touchVisualizer.updated", jsonObjectToMap(response))
        return response
    }

    /**
     * 只画不注入（planning/243 §4.5）。
     *
     * 走 `showTouchVisualizer` 而不是另写一段：与 `inputCommand` 那条路进的是同一段绘制，
     * 两条路画出来必然一致，也不会有一边改了另一边忘了的漂移。
     *
     * 如实回 `drawn`：拿不到前台 Activity（App 刚切后台）就是画不出来，
     * 按 mode 推断会让 server 以为画过了 —— 与 `drawDeviceTouch` 同一个理由。
     */
    private fun handleDrawTouchVisualizer(params: JSONObject?): JSONObject {
        val command = params?.optJSONObject("command")
            ?: return JSONObject().put("ok", false).put("error", "command required")
        val source = params.optString("source").ifEmpty { "agent" }
        val drawn = runOnMain(defaultValue = false) {
            val root = ActivityTracker.currentActivity()?.window?.decorView ?: return@runOnMain false
            showTouchVisualizer(root, command, source)
            true
        }
        return JSONObject().put("ok", true).put("drawn", drawn)
    }

    private fun handleSelectView(params: JSONObject?): JSONObject {
        val oid = selectOid(params)
        val result = runOnMain(defaultValue = JSONObject().put("ok", false).put("error", "main thread timeout")) {
            val activity = ActivityTracker.currentActivity()
                ?: return@runOnMain JSONObject().put("ok", false).put("error", "root view unavailable")
            val roots = activeWindowRoots(activity)
            if (params?.optBoolean("clear", false) == true) {
                clearSelectHighlights(oid)
                return@runOnMain JSONObject().put("ok", true).put("cleared", true)
            }
            if (oid == null) {
                return@runOnMain JSONObject().put("ok", false).put("error", "runtimeId or oid required")
            }
            val target = findViewByOid(roots, oid)
                ?: return@runOnMain JSONObject().put("ok", false).put("error", "view not found")
            val targetRoot = rootContainingView(roots, target) ?: activity.window.decorView
            highlightView(targetRoot, target, selectDurationMs(params))
            JSONObject()
                .put("ok", true)
                .put(
                    "selected",
                    JSONObject()
                        .put("runtimeId", runtimeId(target))
                        .put("oid", System.identityHashCode(target))
                        .put("className", target.javaClass.name)
                        .put("frame", logicalFrameJson(target)),
                )
        }
        EventStore.record(
            "facet.selectView",
            mapOf(
                "success" to result.optBoolean("ok", false),
                "cleared" to result.optBoolean("cleared", false),
                "runtimeId" to result.optJSONObject("selected")?.optString("runtimeId"),
                "oid" to result.optJSONObject("selected")?.optInt("oid"),
            ),
        )
        return result
    }

    private fun handleHitTestAndHighlightAtPoint(params: JSONObject?): JSONObject {
        val pointObj = params?.optJSONObject("point")
        val x = pointObj?.optDouble("x", Double.NaN) ?: Double.NaN
        val y = pointObj?.optDouble("y", Double.NaN) ?: Double.NaN
        if (x.isNaN() || y.isNaN()) {
            return JSONObject().put("ok", false).put("highlighted", false).put("error", "missing point")
        }

        val highlightObj = params?.optJSONObject("highlight")
        val colorHex = highlightObj?.optString("color", "#5B8CFF") ?: "#5B8CFF"
        val durationMs = highlightObj?.optLong("durationMs", 900L) ?: 900L

        return runOnMain(
            defaultValue = JSONObject().put("ok", false).put("highlighted", false).put("error", "main thread timeout"),
            timeoutMs = 3_000L,
        ) {
            val activity = ActivityTracker.currentActivity()
                ?: return@runOnMain JSONObject().put("ok", false).put("highlighted", false).put("error", "no activity")
            val roots = activeWindowRoots(activity)
            val rootView = topmostRootAt(roots, x.toFloat(), y.toFloat()) ?: activity.window.decorView
            val density = hostDensity()
            val screenX = (x * density).toFloat()
            val screenY = (y * density).toFloat()

            val hitStackOuterToInner = mutableListOf<JSONObject>()
            val hitView = findViewAtPointRecursive(rootView, screenX, screenY, hitStackOuterToInner)

            if (hitView != null) {
                val hitStack = hitStackOuterToInner.asReversed()
                val semanticTarget = selectSemanticTarget(roots, hitStack, hitView)
                val targetRoot = rootContainingView(roots, semanticTarget.view) ?: rootView
                highlightAnnotation(targetRoot, semanticTarget.view, colorHex, durationMs)
                JSONObject()
                    .put("ok", true)
                    .put("target", semanticTarget.entry)
                    .put("hitStack", org.json.JSONArray(hitStack.toList()))
                    .put("highlighted", true)
            } else {
                JSONObject()
                    .put("ok", true)
                    .put("highlighted", false)
            }
        }
    }

    private fun findViewAtPointRecursive(view: View, screenX: Float, screenY: Float, hitStack: MutableList<JSONObject>): View? {
        if (!viewCanReceivePointer(view)) return null
        val location = IntArray(2)
        view.getLocationOnScreen(location)
        val left = location[0].toFloat()
        val top = location[1].toFloat()
        val right = left + view.width
        val bottom = top + view.height
        if (screenX < left || screenX > right || screenY < top || screenY > bottom) {
            return null
        }
        // Build internally from outermost to innermost; API response is normalized later.
        hitStack.add(viewAnnotationEntry(view))
        if (view is ViewGroup) {
            // Walk children in reverse order (topmost drawn last = highest z-order)
            for (index in view.childCount - 1 downTo 0) {
                val found = findViewAtPointRecursive(view.getChildAt(index), screenX, screenY, hitStack)
                if (found != null) return found
            }
        }
        return view
    }

    private fun viewAnnotationEntry(view: View): JSONObject {
        val location = IntArray(2)
        view.getLocationOnScreen(location)
        val density = hostDensity()
        val semantics = separateViewTextSemantics(
            text = (view as? TextView)?.text,
            contentDescription = view.contentDescription,
        )
        return JSONObject()
            .put("runtimeId", runtimeId(view))
            .put("nativeOid", System.identityHashCode(view))
            .put("className", view.javaClass.simpleName)
            .put("frame", JSONObject()
                .put("x", round2(location[0].toDouble() / density))
                .put("y", round2(location[1].toDouble() / density))
                .put("w", round2(view.width.toDouble() / density))
                .put("h", round2(view.height.toDouble() / density)))
            .put("text", semantics.text ?: JSONObject.NULL)
            .put("accessibilityLabel", semantics.accessibilityLabel ?: JSONObject.NULL)
            .put("accessibilityId", resourceEntryName(view) ?: JSONObject.NULL)
    }

    private data class SemanticTarget(val view: View, val entry: JSONObject)

    private fun selectSemanticTarget(
        roots: List<WindowRootSnapshot>,
        hitStack: List<JSONObject>,
        deepestView: View,
    ): SemanticTarget {
        // hitStack[0] = innermost (deepest), hitStack[last] = outermost (decor view)
        // If the deepest view is a leaf (TextView/ImageView) and its parent is clickable, prefer the parent
        val isLeafContent = deepestView is TextView || deepestView.javaClass.name.contains("ImageView")
        if (isLeafContent && hitStack.size >= 2) {
            val parentEntry = hitStack[1]
            val parentOid = parentEntry.optInt("nativeOid", -1)
            if (parentOid != -1) {
                val parentView = findViewByOid(roots, parentOid)
                if (parentView != null && parentView.isClickable) {
                    return SemanticTarget(parentView, parentEntry)
                }
            }
        }
        // Prefer clickable views walking up from deepest
        for (entry in hitStack) {
            val oid = entry.optInt("nativeOid", -1)
            if (oid != -1) {
                val v = findViewByOid(roots, oid)
                if (v != null && v.isClickable) {
                    return SemanticTarget(v, entry)
                }
            }
        }
        // Fall back to deepest view
        return SemanticTarget(deepestView, hitStack.firstOrNull() ?: viewAnnotationEntry(deepestView))
    }

    private fun highlightAnnotation(root: View, target: View, colorHex: String, durationMs: Long) {
        val rootGroup = root as? ViewGroup ?: return
        val parsedColor = parseHexColor(colorHex) ?: Color.rgb(91, 140, 255)

        val rootLocation = IntArray(2)
        val targetLocation = IntArray(2)
        root.getLocationOnScreen(rootLocation)
        target.getLocationOnScreen(targetLocation)
        val rect = RectF(
            (targetLocation[0] - rootLocation[0] - 2).toFloat(),
            (targetLocation[1] - rootLocation[1] - 2).toFloat(),
            (targetLocation[0] - rootLocation[0] + target.width + 2).toFloat(),
            (targetLocation[1] - rootLocation[1] + target.height + 2).toFloat(),
        )
        val overlay = AnnotationHighlightView(rootGroup.context, rect, parsedColor).apply {
            isClickable = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        rootGroup.addView(
            overlay,
            ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        overlay.postDelayed({
            (overlay.parent as? ViewGroup)?.removeView(overlay)
        }, durationMs)
    }

    private fun handleGetViewDetail(params: JSONObject?): DisplayItem? {
        val oid = selectOid(params) ?: return null
        return runOnMain(defaultValue = null as DisplayItem?) {
            val activity = ActivityTracker.currentActivity() ?: return@runOnMain null
            val target = findViewByOid(activeWindowRoots(activity), oid) ?: return@runOnMain null
            val deadline = CaptureDeadline(2_000L)
            val capture = ViewDataProviderRegistry.openCapture(
                ViewDataCaptureContext(deadline = deadline, designTokens = params?.optBoolean("designTokens", false) == true),
            )
            try {
                displayItem(target, capture = capture, deadline = deadline)
            } finally {
                capture.close()
            }
        }
    }

    private fun handleGetViewScreenshotsMessages(tag: Int, params: JSONObject?): List<String> {
        val tasks = screenshotTasks(params)
        val oids = screenshotOids(params)
        val events = runOnMain(defaultValue = emptyList<JSONObject>(), timeoutMs = 5_000L) {
            val activity = ActivityTracker.currentActivity() ?: return@runOnMain emptyList()
            val roots = activeWindowRoots(activity)
            val targets = oids.mapNotNull { oid -> findViewByOid(roots, oid)?.let { oid to it } }
            val totalCount = targets.size * tasks.size
            val output = ArrayList<JSONObject>()
            targets.forEach { (oid, view) ->
                tasks.forEach { task ->
                    renderViewScreenshot(view, task)?.let { shot ->
                        output.add(
                            MessageCodec.viewScreenshotEventJson(
                                oid = oid,
                                task = task,
                                base64 = shot.base64,
                                width = shot.width,
                                height = shot.height,
                                index = output.size,
                                totalCount = totalCount,
                            )
                        )
                    }
                }
            }
            EventStore.record("facet.viewScreenshots.generated", mapOf("requested" to oids.size, "events" to output.size))
            output
        }
        val messages = ArrayList<String>(events.size + 1)
        messages.add(MessageCodec.encodeResponse(tag, MessageCodec.getViewScreenshotsResultJson(events.size)))
        events.forEach { event ->
            messages.add(MessageCodec.encodeEvent("viewScreenshot", event))
        }
        return messages
    }

    private fun handleDevicePluginCancel(tag: Int, params: JSONObject?): String {
        val requestId = params?.optString("requestId", "") ?: ""
        return try {
            DevicePluginRuntime.cancelInvocation(requestId)
            MessageCodec.encodeResponse(tag, JSONObject().apply {
                put("ok", true)
                put("requestId", requestId)
            })
        } catch (e: Exception) {
            MessageCodec.encodeResponse(tag, JSONObject().apply {
                put("requestId", requestId)
                put("error", JSONObject().apply {
                    put("code", "E_CANCEL_FAILED")
                    put("message", e.message ?: "unknown")
                    put("retryable", false)
                })
            })
        }
    }

    private fun handleDevicePluginSubscribe(tag: Int, params: JSONObject?): String {
        val capabilityId = params?.optString("capabilityId", "") ?: ""
        return try {
            val eventsArr = params?.optJSONArray("events")
            val events = (0 until (eventsArr?.length() ?: 0)).map { eventsArr!!.getString(it) }
            val subscriptionId = DevicePluginRuntime.subscribe(capabilityId, events)
            MessageCodec.encodeResponse(tag, JSONObject().apply {
                put("subscriptionId", subscriptionId)
            })
        } catch (e: DevicePluginError) {
            MessageCodec.encodeResponse(tag, JSONObject().apply {
                put("capabilityId", capabilityId)
                put("error", JSONObject().apply {
                    put("code", e.code)
                    put("message", e.message ?: "unknown")
                    put("retryable", false)
                })
            })
        } catch (e: Exception) {
            MessageCodec.encodeResponse(tag, JSONObject().apply {
                put("capabilityId", capabilityId)
                put("error", JSONObject().apply {
                    put("code", "E_SUBSCRIBE_FAILED")
                    put("message", e.message ?: "unknown")
                    put("retryable", false)
                })
            })
        }
    }

    private fun handleDevicePluginUnsubscribe(tag: Int, params: JSONObject?): String {
        val subscriptionId = params?.optString("subscriptionId", "") ?: ""
        return try {
            DevicePluginRuntime.unsubscribe(subscriptionId)
            MessageCodec.encodeResponse(tag, JSONObject().apply {
                put("ok", true)
                put("subscriptionId", subscriptionId)
            })
        } catch (e: Exception) {
            MessageCodec.encodeResponse(tag, JSONObject().apply {
                put("subscriptionId", subscriptionId)
                put("error", JSONObject().apply {
                    put("code", "E_UNSUBSCRIBE_FAILED")
                    put("message", e.message ?: "unknown")
                    put("retryable", false)
                })
            })
        }
    }

    private fun handleDevicePluginInvoke(tag: Int, params: JSONObject?): String {
        val capabilityId = params?.optString("capabilityId", "") ?: ""
        val method = params?.optString("method", "") ?: ""
        val payload = params?.optJSONObject("payload") ?: JSONObject()
        val requestId = params?.optString("requestId", "") ?: ""
        val timeoutMs = params?.optLong("timeoutMs", 0) ?: 0
        val version = DevicePluginRuntime.capabilityVersion(capabilityId) ?: "unknown"

        return try {
            val result = DevicePluginRuntime.invoke(capabilityId, method, payload, requestId, timeoutMs)
            val body = JSONObject().apply {
                put("requestId", requestId)
                put("capabilityId", capabilityId)
                put("capabilityVersion", result.optString("capabilityVersion", version))
                put("result", devicePluginInvokeResultValue(result))
            }
            MessageCodec.encodeResponse(tag, body)
        } catch (e: DevicePluginError) {
            val body = JSONObject().apply {
                put("requestId", requestId)
                put("capabilityId", capabilityId)
                put("capabilityVersion", version)
                put("error", JSONObject().apply {
                    put("code", e.code)
                    put("message", e.message ?: "unknown")
                    put("retryable", false)
                })
            }
            MessageCodec.encodeResponse(tag, body)
        } catch (e: Exception) {
            val body = JSONObject().apply {
                put("requestId", requestId)
                put("capabilityId", capabilityId)
                put("capabilityVersion", version)
                put("error", JSONObject().apply {
                    put("code", "E_INVOKE_FAILED")
                    put("message", e.message ?: "unknown")
                    put("retryable", false)
                })
            }
            MessageCodec.encodeResponse(tag, body)
        }
    }

    private fun popupShieldResponse(config: JSONObject): JSONObject =
        JSONObject()
            .put("ok", true)
            .put("config", config)

    private fun performHandshake(socket: Socket) {
        val reader = BufferedReader(InputStreamReader(socket.getInputStream(), Charsets.US_ASCII))
        var key: String? = null
        while (true) {
            val line = reader.readLine() ?: break
            if (line.isEmpty()) break
            val separator = line.indexOf(':')
            if (separator > 0 && line.substring(0, separator).trim().equals("Sec-WebSocket-Key", ignoreCase = true)) {
                key = line.substring(separator + 1).trim()
            }
        }
        val accept = websocketAccept(key ?: error("missing Sec-WebSocket-Key"))
        val response = listOf(
            "HTTP/1.1 101 Switching Protocols",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Accept: $accept",
            "",
            "",
        ).joinToString("\r\n")
        socket.getOutputStream().write(response.toByteArray(Charsets.US_ASCII))
    }

    private fun websocketAccept(key: String): String {
        val digest = MessageDigest.getInstance("SHA-1")
            .digest((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toByteArray(Charsets.US_ASCII))
        return AndroidBase64.encodeToString(digest, AndroidBase64.NO_WRAP)
    }

    private fun makeDeviceInfo(): GetDeviceInfoResult {
        val density = hostDensity()
        // planning/208：这里必须是**显示屏**尺寸。过去 API 30+ 报的是 app 窗口，窗口化时宿主侧
        // 把它当显示屏用，于是 LiveView 黑边 / 点击偏移 / 快照拉伸。
        val displayPx = readDisplaySizePx(context)
        val screen = displayPx?.let { displaySizeDp(it.first, it.second, density) }
        val packageInfo = context.packageManager.getPackageInfo(context.packageName, 0)
        val appVersion = packageInfo.versionName ?: "0"
        val deviceName = runCatching {
            Settings.Global.getString(context.contentResolver, "device_name")
        }.getOrNull()?.takeIf { it.isNotBlank() }
        return GetDeviceInfoResult(
            deviceType = "android",
            deviceName = deviceName,
            deviceModel = AndroidDeviceIdentity.displayModel(Build.MODEL),
            modelIdentifier = AndroidDeviceIdentity.modelIdentifier(Build.MANUFACTURER, Build.PRODUCT, Build.DEVICE),
            osVersion = Build.VERSION.RELEASE ?: "unknown",
            appBundleId = context.packageName,
            appVersion = appVersion,
            appBuildId = Facet.currentAppBuildId(),
            screenWidth = screen?.width ?: 0,
            screenHeight = screen?.height ?: 0,
            screenScale = density,
            windowScreenFrame = runOnMain(null, timeoutMs = 1_000L) { keyWindowScreenFrameDp(density) },
            sdkVersion = configuration.sdkVersion,
            applicationDeviceId = configuration.applicationDeviceId
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?: Facet.currentApplicationDeviceId(),
            stableDeviceId = StableDeviceId.get(context),
            applicationState = ActivityTracker.applicationState(),
        )
    }

    /**
     * key window 在显示屏坐标系里的 frame（dp）。`makeDeviceInfo()` 与 `makeHierarchySnapshotAsync()`
     * 共用这一份——两处各算一遍正是 planning/208 那个 bug 的成因。必须在主线程调用。
     */
    private fun keyWindowScreenFrameDp(density: Float): RectPayload? {
        val activity = ActivityTracker.currentActivity()
        val keyRoot = activity?.let { activeWindowRoots(it) }?.firstOrNull { it.representedAsKeyWindow }?.root
            ?: activity?.window?.decorView
            ?: return null
        val location = IntArray(2)
        keyRoot.getLocationOnScreen(location)
        return windowFrameDp(location, keyRoot.width, keyRoot.height, density)
    }

    private fun makeScreenshot(): GetScreenshotResult =
        runOnMain(GetScreenshotResult(base64 = "", width = 0, height = 0, format = "png")) {
            val activity = ActivityTracker.currentActivity() ?: return@runOnMain GetScreenshotResult(
                base64 = "",
                width = 0,
                height = 0,
                format = "png",
            )
            val roots = activeWindowRoots(activity)
            val baseRoot = roots.firstOrNull { it.representedAsKeyWindow }?.root ?: activity.window.decorView
            val width = baseRoot.width
            val height = baseRoot.height
            if (width <= 0 || height <= 0) {
                return@runOnMain GetScreenshotResult(base64 = "", width = 0, height = 0, format = "png")
            }
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            val baseLocation = IntArray(2)
            baseRoot.getLocationOnScreen(baseLocation)
            roots.sortedBy { it.level }.forEach { window ->
                val root = window.root
                if (!rootCanBeCaptured(root)) return@forEach
                val location = IntArray(2)
                root.getLocationOnScreen(location)
                canvas.save()
                canvas.translate((location[0] - baseLocation[0]).toFloat(), (location[1] - baseLocation[1]).toFloat())
                root.draw(canvas)
                canvas.restore()
                SurfaceViewCompositor.compositeSurfaceViews(root, bitmap, baseLocation)
            }
            // getScreenshot 恒为应用内渲染,捕不到跨进程 IME → 键盘可见时画占位块补上。
            // (LiveView 走 MediaProjection 时画面已含真实键盘,占位块 gate 在 LiveViewSession 侧处理)
            val imeBottomPx = KeyboardOverlay.imeBottomPx(baseRoot)
            if (imeBottomPx > 0) {
                KeyboardOverlay.draw(canvas, (height - imeBottomPx).toFloat(), width.toFloat(), height.toFloat(), context.resources.displayMetrics.density)
            }
            val bytes = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, bytes)
            bitmap.recycle()
            GetScreenshotResult(
                base64 = AndroidBase64.encodeToString(bytes.toByteArray(), AndroidBase64.NO_WRAP),
                width = width,
                height = height,
                format = "png",
            )
        }

    /**
     * 软键盘合成节点:跨进程 IME 不在本进程视图树里,按 ime insets 合成一个顶层
     * 不透明叶子节点。frame 为像素(与其它 displayItem 同空间,gateway 再 scale)。
     * cls="SoftKeyboard" + source/virtual 标记;flag(occluder/contentUnavailable)由 server 按 className 约定补。
     */
    private fun keyboardNodeItem(root: View): DisplayItem? {
        val ime = KeyboardOverlay.imeBottom(root) ?: return null
        val bottomPx = ime.px
        if (bottomPx <= 0 || root.width <= 0 || root.height <= 0) return null
        val w = root.width.toDouble()
        val topPx = (root.height - bottomPx).toDouble()
        val h = bottomPx.toDouble()
        return DisplayItem(
            cls = "SoftKeyboard",
            oid = KEYBOARD_SYNTHETIC_OID,
            frame = com.facet.sdk.transport.RectPayload(x = 0.0, y = topPx, width = w, height = h),
            bounds = com.facet.sdk.transport.RectPayload(x = 0.0, y = 0.0, width = w, height = h),
            alpha = 1f, isHidden = false,
            accessibilityIdentifier = null, accessibilityLabel = "软键盘", text = null,
            // 314 §3.1 —— 键盘是跨进程的，这些状态我们观测不到。此前写死 false 等于断言
            // 「键盘明确不可点击」；它不可点的依据是 server 按 className 补的
            // contentUnavailable / occluder，不是这里编出来的 false。与 iOS 侧同款处理。
            click = null, longClick = null, enabled = null, selected = null, focused = null,
            scrollable = null, scrollDirection = null, backgroundColor = null, cornerRadius = null,
            textColor = null, textSize = null, textFont = null, textWeight = null, textMaxLines = null,
            textAlignment = null, lineHeight = null, lineSpacing = null, lineCount = null, truncated = null,
            textInnerBoundsX = null, textInnerBoundsY = null, textInnerBoundsW = null, textInnerBoundsH = null,
            clipsToBounds = null, scrollOffsetX = null, scrollOffsetY = null, contentWidth = null, contentHeight = null,
            contentInsetTop = null, contentInsetLeft = null, contentInsetBottom = null, contentInsetRight = null,
            safeAreaTop = null, safeAreaLeft = null, safeAreaBottom = null, safeAreaRight = null,
            elevation = null, rotation = null, scaleX = null, scaleY = null, borderWidth = null, borderColor = null,
            classChain = null, hostViewController = null,
            source = "keyboard-insets", virtual = true,
            properties = mapOf("keyboardFrameSource" to ime.source.wire),
            subitems = emptyList(),
        )
    }

    private fun scaleCollectorItem(
        item: DisplayItem, dpr: Float, offsetX: Double, offsetY: Double,
    ): DisplayItem {
        val scaledFrame = com.facet.sdk.transport.RectPayload(
            x = item.frame.x * dpr + offsetX,
            y = item.frame.y * dpr + offsetY,
            width = item.frame.width * dpr,
            height = item.frame.height * dpr,
        )
        val scaledSubs = item.subitems.map { sub ->
            scaleCollectorItem(sub, dpr, offsetX, offsetY)
        }
        // DOM range geometry is emitted by the WebView collector in the same collector-local CSS
        // coordinate space as frame. It needs the identical CSS -> device-px scale and host
        // translation before the gateway turns it into ViewNode.textStyle.innerBounds.
        val isWebViewDom = item.source == "webview"
        return item.copy(
            frame = scaledFrame,
            textInnerBoundsX = if (isWebViewDom) item.textInnerBoundsX?.times(dpr)?.plus(offsetX.toFloat()) else item.textInnerBoundsX,
            textInnerBoundsY = if (isWebViewDom) item.textInnerBoundsY?.times(dpr)?.plus(offsetY.toFloat()) else item.textInnerBoundsY,
            textInnerBoundsW = if (isWebViewDom) item.textInnerBoundsW?.times(dpr) else item.textInnerBoundsW,
            textInnerBoundsH = if (isWebViewDom) item.textInnerBoundsH?.times(dpr) else item.textInnerBoundsH,
            subitems = scaledSubs,
        )
    }

    private fun makeHierarchySnapshotAsync(params: JSONObject?, callback: (HierarchyCaptureOutcome) -> Unit) {
        val totalBudgetMs = params?.optLong("timeoutMs", 9_000L)?.coerceIn(1_000L, 9_000L) ?: 9_000L
        val minimal = params?.optString("captureMode") == "minimal"
        val designTokens = params?.optBoolean("designTokens", false) == true
        val startedAt = SystemClock.elapsedRealtime()
        val deadline = CaptureDeadline(totalBudgetMs)
        val density = hostDensity()
        val activity = ActivityTracker.currentActivity()
        val state = if (activity != null) "foreground" else "background"
        val appStateContext = snapshotAppStateContext(state, activity?.javaClass?.name)

        val collectorBudgetMs = minOf(2_500L, maxOf(250L, deadline.remainingMs() / 3L))
        // minimal 同样要 prefetch：Flutter / WebView 的子树只有 collector 采得到，跳过它们
        // 在线 selector（query / wait / tap）在这些页上就一个节点都找不到（planning/335）。
        // minimal 省的是证据（关联数据、绘制 / DOM / 渲染证据），不是内容。
        val prefetchComplete: ((CollectorRegistry.PrefetchResult) -> Unit) -> Unit = { done ->
            CollectorRegistry.prefetchAll(timeoutMs = collectorBudgetMs, onComplete = done)
        }
        prefetchComplete prefetchDone@{ prefetch ->
            if (deadline.isCancelled()) {
                callback(HierarchyCaptureOutcome.Failure(
                    code = "E_HIERARCHY_COLLECTOR_TIMEOUT",
                    message = "Hierarchy collector phase exceeded its deadline",
                    stage = "collector_timeout",
                    elapsedMs = SystemClock.elapsedRealtime() - startedAt,
                ))
                return@prefetchDone
            }
            val captureContext = ViewDataCaptureContext(deadline = deadline, designTokens = designTokens)
            val mainResult = runHierarchyOnMain(deadline) {
                deadline.throwIfCancelled("main_queue")
                val providerCapture = ViewDataProviderRegistry.openCapture(captureContext)
                try {
                val roots = activity?.let { activeWindowRoots(it) } ?: emptyList()
                val keyRoot = roots.firstOrNull { it.representedAsKeyWindow }?.root ?: activity?.window?.decorView
                val windowScreenFrame = keyRoot?.let { root ->
                    val location = IntArray(2)
                    root.getLocationOnScreen(location)
                    windowFrameDp(location, root.width, root.height, density)
                }
                // planning/65：持有者溯源在遍历前一次扫完（同一段主线程时间），遍历时按对象身份查表。
                val ivarTraceScope = Facet.ivarTraceScope
                val ivarTraces = if (!minimal && ivarTraceScope != IvarTraceScope.OFF) {
                    IvarTracer.trace(roots.map { it.root }, activity, ivarTraceScope)
                } else null
                val items = roots
                    .map { window ->
                        deadline.throwIfCancelled("traversal")
                        displayItem(
                            window.root,
                            representedAsKeyWindow = window.representedAsKeyWindow,
                            windowLevel = window.level,
                            capture = providerCapture,
                            deadline = deadline,
                            minimal = minimal,
                            ivarTraces = ivarTraces,
                        ).copy(windowInputIdentity = com.facet.sdk.paint.AndroidWindowIdentity.collect(window.root))
                    }
                    .let { base ->
                        // 软键盘不在本进程视图树里,可见时追加合成节点(顶层置尾 = z-order 最高)。
                        val kbItem = keyRoot?.let { keyboardNodeItem(it) }
                        if (kbItem != null) base + kbItem else base
                    }
                HierarchySnapshotResult(
                    appInfo = HierarchyAppInfo(
                        deviceType = "android",
                        screenScale = density,
                        appState = state,
                        appStateContext = appStateContext,
                    ),
                    displayItems = items,
                    sharedAssociatedData = captureContext.sharedData.snapshot(),
                    windowScreenFrame = windowScreenFrame,
                    captureDiagnostics = mapOf(
                        "captureId" to captureContext.captureId,
                        "collectorMs" to prefetch.elapsedMs,
                        "paintInspection" to com.facet.sdk.paint.AndroidPaintInspector.status,
                        "paintInspectionInitializationMs" to com.facet.sdk.paint.AndroidPaintInspector.initializationMs,
                        "collectorTimedOutSources" to prefetch.timedOutSources,
                        "nodeCount" to items.sumOf { countDisplayItems(it) },
                        "captureMode" to if (minimal) "minimal" else "full",
                        "ivarTraceScope" to ivarTraceScope.wire,
                        // 业务 provider（OneArch、设计 Token……）在遍历里花的时间：主线程上的，算在 mainAndTraversalMs 里
                        "viewDataProviderMs" to providerCapture.elapsedMs,
                        "viewDataProviderMsByProvider" to providerCapture.elapsedMsByProvider(),
                    ) + (providerCapture.diagnosticsByProvider().takeIf { it.isNotEmpty() }
                        ?.let { mapOf("viewDataProviderDiagnostics" to it) } ?: emptyMap()) + (ivarTraces?.let {
                        mapOf(
                            "ivarTraceMs" to it.elapsedMs,
                            "ivarTraceHosts" to it.hostCount,
                            "ivarTraceReads" to it.fieldReads,
                            "ivarTracedNodes" to items.sumOf { item -> countTracedItems(item) },
                        )
                    } ?: emptyMap()),
                    treeReadiness = hierarchyTreeReadiness(activity, keyRoot, items),
                )
                } finally {
                    providerCapture.close()
                }
            }
            when (mainResult) {
                is MainThreadCaptureResult.Success -> {
                    val diagnostics = LinkedHashMap(mainResult.value.captureDiagnostics ?: emptyMap())
                    diagnostics["mainQueueMs"] = mainResult.queueWaitMs
                    diagnostics["mainAndTraversalMs"] = mainResult.elapsedMs
                    diagnostics["totalBuildMs"] = SystemClock.elapsedRealtime() - startedAt
                    android.util.Log.i("FacetSnapshot", "diagnostics=${diagnostics}")
                    callback(HierarchyCaptureOutcome.Success(mainResult.value.copy(captureDiagnostics = diagnostics)))
                }
                is MainThreadCaptureResult.Failure -> {
                    val stage = mainResult.stage
                    callback(HierarchyCaptureOutcome.Failure(
                        code = when (stage) {
                            "main_queue" -> "E_HIERARCHY_MAIN_QUEUE_TIMEOUT"
                            "traversal" -> "E_HIERARCHY_TRAVERSAL_TIMEOUT"
                            "provider" -> "E_HIERARCHY_PROVIDER_TIMEOUT"
                            else -> "E_HIERARCHY_CAPTURE_FAILED"
                        },
                        message = mainResult.error?.message ?: "Hierarchy capture failed during $stage",
                        stage = "${stage}_timeout",
                        elapsedMs = SystemClock.elapsedRealtime() - startedAt,
                    ))
                }
            }
        }
    }

    private fun countDisplayItems(item: DisplayItem): Int =
        1 + item.subitems.sumOf { countDisplayItems(it) }

    /**
     * 视图树的**内容就绪度**（planning/245 §4.2）。纯读判定，不影响 displayItems 组装。
     *
     * 服务端看到的"SDK 刚连上、窗口层级还没建起来"与"这一页真的没有可见元素"是同一个形状
     * ——一个 root、底下什么都没有、返回成功。分得开这两者的事实只在 app 进程内。
     *
     * 判据全是明确的生命周期事实，**不是阈值**：
     * - `warming`：一个 root 都没有 / key root 还没 attach 到 window / key root 还没量出尺寸
     * - `empty`：层级建好了，树里却除 root 本身外一个子节点都没有
     * - `ready`：其余
     *
     * **`activity == null` 时返回 null（不报）**：那既可能是冷启还没起 Activity，也可能是
     * 已经切到后台，Android 侧没有 iOS `sceneActivationState` 那样能分开两者的信号。
     * 猜一个比不报更坏 —— 服务端会落 `unknown`，那是诚实的答案。
     */
    private fun hierarchyTreeReadiness(
        activity: android.app.Activity?,
        keyRoot: View?,
        items: List<DisplayItem>,
    ): String? {
        if (activity == null) return null
        if (keyRoot == null) return "warming"
        if (!keyRoot.isAttachedToWindow) return "warming"
        if (keyRoot.width <= 0 || keyRoot.height <= 0) return "warming"
        if (items.isEmpty()) return "warming"
        return if (items.any { it.subitems.isNotEmpty() }) "ready" else "empty"
    }

    private fun countTracedItems(item: DisplayItem): Int =
        (if (item.ivarTraces?.isNotEmpty() == true) 1 else 0) + item.subitems.sumOf { countTracedItems(it) }

    private fun <T> runHierarchyOnMain(deadline: CaptureDeadline, block: () -> T): MainThreadCaptureResult<T> {
        val postedAt = SystemClock.elapsedRealtime()
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return try {
                MainThreadCaptureResult.Success(block(), 0L, SystemClock.elapsedRealtime() - postedAt)
            } catch (error: HierarchyCaptureTimeout) {
                MainThreadCaptureResult.Failure(error.stage, error)
            } catch (error: Throwable) {
                MainThreadCaptureResult.Failure("traversal", error)
            }
        }

        val result = AtomicReference<MainThreadCaptureResult<T>?>(null)
        val latch = CountDownLatch(1)
        val started = AtomicBoolean(false)
        val mainHandler = Handler(Looper.getMainLooper())
        val runnable = Runnable {
            started.set(true)
            val beganAt = SystemClock.elapsedRealtime()
            result.set(try {
                deadline.throwIfCancelled("main_queue")
                MainThreadCaptureResult.Success(
                    value = block(),
                    queueWaitMs = beganAt - postedAt,
                    elapsedMs = SystemClock.elapsedRealtime() - beganAt,
                )
            } catch (error: HierarchyCaptureTimeout) {
                MainThreadCaptureResult.Failure(error.stage, error)
            } catch (error: Throwable) {
                MainThreadCaptureResult.Failure("traversal", error)
            })
            latch.countDown()
        }
        mainHandler.post(runnable)
        val completed = latch.await(deadline.remainingMs(), TimeUnit.MILLISECONDS)
        if (!completed) {
            deadline.cancel()
            if (!started.get()) mainHandler.removeCallbacks(runnable)
            return MainThreadCaptureResult.Failure(if (started.get()) "traversal" else "main_queue")
        }
        return result.get() ?: MainThreadCaptureResult.Failure("traversal")
    }

    private fun snapshotAppStateContext(state: String, topActivity: String?): JSONObject {
        val appState = try {
            val snapshot = Facet.appStateProvider?.invoke(context)
            snapshot ?: lifecycleOnlyAppState(state)
        } catch (_: Throwable) {
            lifecycleOnlyAppState(state)
        }
        return addTopActivityHint(appState, topActivity)
    }

    private fun lifecycleOnlyAppState(state: String): JSONObject =
        JSONObject().put(
            "lifecycle",
            JSONObject()
                .put("phase", if (state == "background") "background" else "foreground")
                .put("sinceMs", 0),
        )

    private fun activeWindowRoots(activity: android.app.Activity): List<WindowRootSnapshot> {
        val activityRoot = activity.window.decorView
        val orderedRoots = ArrayList<View>()
        orderedRoots.add(activityRoot)
        orderedRoots.addAll(reflectWindowManagerRoots().filter { it !== activityRoot })

        val seen = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<View, Boolean>())
        val captured = ArrayList<WindowRootSnapshot>()
        orderedRoots.forEach { root ->
            if (!seen.add(root) || !rootCanBeCaptured(root)) return@forEach
            val isActivityRoot = root === activityRoot
            val rootType = windowType(root)
            val level = if (rootType != null) {
                rootType.toFloat() + captured.size / 1000f
            } else {
                captured.size.toFloat()
            }
            captured.add(
                WindowRootSnapshot(
                    root = root,
                    level = level,
                    representedAsKeyWindow = isActivityRoot,
                )
            )
        }
        return captured.ifEmpty {
            listOf(WindowRootSnapshot(root = activityRoot, level = 0f, representedAsKeyWindow = true))
        }
    }

    private fun reflectWindowManagerRoots(): List<View> {
        return try {
            val clazz = Class.forName("android.view.WindowManagerGlobal")
            val instance = clazz.getDeclaredMethod("getInstance").invoke(null)
            val viewsField = clazz.getDeclaredField("mViews")
            viewsField.isAccessible = true
            val raw = viewsField.get(instance)
            when (raw) {
                is List<*> -> raw.filterIsInstance<View>()
                is Array<*> -> raw.filterIsInstance<View>()
                else -> emptyList()
            }
        } catch (error: Throwable) {
            Log.w("FacetSDK", "Unable to enumerate WindowManagerGlobal roots", error)
            emptyList()
        }
    }

    private fun rootCanBeCaptured(root: View): Boolean =
        root.isAttachedToWindow &&
            root.visibility == View.VISIBLE &&
            root.isShown &&
            root.width > 0 &&
            root.height > 0 &&
            !isSdkOverlay(root)

    private fun windowType(root: View): Int? =
        (root.layoutParams as? android.view.WindowManager.LayoutParams)?.type

    private fun handleInputCommand(params: org.json.JSONObject?): InputCommandResult {
        val command = params?.optJSONObject("command") ?: params ?: return InputCommandResult(success = false, guardPassed = false)
        val kind = command.optString("kind", "")
        val textConnection = AtomicReference<InputConnection?>(null)
        val textHandler = AtomicReference<Handler?>(null)
        val expectedRuntimeId = params?.optString("expectedRuntimeId", "")?.takeIf { it.isNotBlank() }
        val duration = when (kind) {
            "longPress" -> command.optLong("durationMs", 600L)
            "swipe" -> command.optLong("durationMs", 250L) + command.optLong("holdAtEndMs", 0L)
            else -> 0L
        }
        var result = runOnMain(defaultValue = InputCommandResult(success = false, guardPassed = false), timeoutMs = duration + 2_000L) {
            val t0 = android.os.SystemClock.uptimeMillis()
            val activity = ActivityTracker.currentActivity()
                ?: return@runOnMain InputCommandResult(success = false, guardPassed = false)
            val t1 = android.os.SystemClock.uptimeMillis()
            val roots = activeWindowRoots(activity)
            val t2 = android.os.SystemClock.uptimeMillis()
            val root = inputRootForCommand(roots, kind, command) ?: activity.window.decorView
            val t3 = android.os.SystemClock.uptimeMillis()
            val expectedTarget = expectedRuntimeId?.let { findViewByRuntimeId(roots, it) }
            val t4 = android.os.SystemClock.uptimeMillis()
            val got = inputGuardTarget(root, kind, command)?.let { runtimeNodeIdentity(it) }
            if (expectedRuntimeId != null && got?.runtimeId != expectedRuntimeId) {
                // Virtual node guard: if expectedRuntimeId refers to a collector-backed node,
                // the native hit test lands on the host view (e.g. FlutterView), not the
                // virtual node. Accept the guard if the hit view is a collector host.
                val source = Regex("^@(?:ios|android)-([a-z]+)-\\d+$").find(expectedRuntimeId)?.groupValues?.getOrNull(1)
                val hitView = inputGuardTarget(root, kind, command)
                val hitIsCollectorHost = hitView?.let { CollectorRegistry.collectorFor(it) } != null
                if (source == null || !hitIsCollectorHost) {
                    val expected = expectedRuntimeId.let { id ->
                        findViewByRuntimeId(roots, id)?.let { runtimeNodeIdentity(it) }
                            ?: RuntimeNodeIdentity(runtimeId = id)
                    }
                    return@runOnMain InputCommandResult(
                        success = false,
                        guardPassed = false,
                        expected = expected,
                        got = got,
                        mismatch = got?.let {
                            InputMismatch(
                                expected = expected,
                                got = it,
                                reason = "expectedRuntimeId mismatch"
                            )
                        }
                    )
                }
            }
            val success = when (kind) {
                // clickStrategy 与守卫解耦（planning/301 §9.6）：缺省 AUTO = 此前行为。
                "tap" -> dispatchTap(
                    root, command.optFloat("x"), command.optFloat("y"), expectedTarget,
                    parseTapStrategy(command.optString("clickStrategy", null)),
                )
                "doubleTap" -> dispatchDoubleTap(root, command.optFloat("x"), command.optFloat("y"), command.optLong("intervalMs", 80L))
                "longPress" -> dispatchLongPress(root, command.optFloat("x"), command.optFloat("y"), command.optLong("durationMs", 600L))
                "swipe" -> dispatchSwipe(root, command)
                "touchBegan" -> dispatchStreamingTouchBegan(root, command)
                "touchMoved" -> dispatchStreamingTouchMoved(root, command)
                "touchEnded" -> dispatchStreamingTouchEnded(root, command)
                "text" -> {
                    if (command.optString("text", "").isEmpty()) true else {
                        val connection = focusedInputConnection(root, EditorInfo())
                        textConnection.set(connection)
                        if (connection != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                            textHandler.set(connection.handler)
                        }
                        connection != null
                    }
                }
                "key" -> dispatchKey(root, command.optString("key", ""))
                "dismissKeyboard" -> dismissKeyboard(root)
                else -> false
            }
            if (success) {
                // source 是请求级字段（与 command 平级），缺省 "agent"：MCP/CLI 不会设它。
                showTouchVisualizer(root, command, params?.optString("source", "agent") ?: "agent")
            }
            val t5 = android.os.SystemClock.uptimeMillis()
            android.util.Log.i("FacetInput", "timing kind=$kind t0->1=${t1-t0}ms(activity) t1->2=${t2-t1}ms(roots) t2->3=${t3-t2}ms(inputRoot) t3->4=${t4-t3}ms(runtimeId) t4->5=${t5-t4}ms(guard+dispatch+visual) total=${t5-t0}ms")
            InputCommandResult(
                success = success,
                // planning/301 §9.8 —— `guardPassed` 只回答**守卫过没过**，不掺派发成没成。
                //
                // 此前写的是 `expectedRuntimeId?.let { success }`，把两件事合成了一个值：
                // 能走到这里就说明上面的 hit-test 比对**已经通过**（不通过的在上面就带
                // mismatch 提前返回了），所以这里恒为 true。合并的代价在 2026-09-04 真机上
                // 现了形：坐标派发未被消费时 `success=false`，于是守卫明明匹配
                // （`got.runtimeId` == expected、连 mismatch 都没有）却被报成
                // 「hit-test guard failed」—— 调用方会去查一个根本不存在的命中问题。
                // 派发成没成看 `success`，两个字段各答各的。
                guardPassed = expectedRuntimeId?.let { true },
                got = got
            )
        }
        val connection = textConnection.get()
        if (kind == "text" && result.success && connection != null) {
            // Prepare the connection on UI, then release UI before waiting on WebView's IME thread.
            val handler = textHandler.get() ?: Handler(Looper.getMainLooper())
            result = result.copy(success = runOnInputHandler(handler) {
                commitEditorText(connection, command.optString("text", ""))
            })
        }
        EventStore.record(
            "facet.input.$kind",
            mapOf(
                "success" to result.success,
                "guardPassed" to (result.guardPassed ?: false),
                "gotRuntimeId" to (result.got?.runtimeId ?: ""),
                "gotClassName" to (result.got?.className ?: "")
            )
        )
        return result
    }

    private fun displayItem(
        view: View,
        representedAsKeyWindow: Boolean? = null,
        windowLevel: Float? = null,
        capture: ViewDataRegistryCapture? = null,
        deadline: CaptureDeadline? = null,
        minimal: Boolean = false,
        ivarTraces: IvarTraceIndex? = null,
    ): DisplayItem {
        deadline?.throwIfCancelled("traversal")
        val location = IntArray(2)
        view.getLocationOnScreen(location)
        val density = hostDensity()
        val tv = view as? TextView
        val semantics = separateViewTextSemantics(
            text = tv?.text,
            contentDescription = view.contentDescription,
        )
        // Collector dispatch belongs to the current node, not its parent's child loop. This keeps
        // the real framework host in the tree exactly once and lets the collector replace only the
        // host's rendering internals with its virtual subtree.
        val collector = CollectorRegistry.collectorFor(view)
        val collectedItems = if (collector != null) collector.collectSubtree(view) else emptyList()
        val frameworkHint = KnownFrameworkDetector.detect(view)
        val frameworkStrategy = frameworkChildStrategy(collectedItems.size, frameworkHint != null)
        val children = when (frameworkStrategy) {
            FrameworkChildStrategy.HOST_WITH_COLLECTED_SUBTREE -> collectedItems.map { item ->
                scaleCollectorItem(item, view.resources.displayMetrics.density.takeIf { it > 0f } ?: 1f, location[0].toDouble(), location[1].toDouble())
            }
            FrameworkChildStrategy.HOST_WITH_PLACEHOLDER -> {
                val hint = frameworkHint!!
                listOf(DisplayItem(
                    cls = hint.name, oid = System.identityHashCode(view),
                    frame = com.facet.sdk.transport.RectPayload(location[0].toDouble(), location[1].toDouble(), view.width.toDouble(), view.height.toDouble()),
                    bounds = com.facet.sdk.transport.RectPayload(0.0, 0.0, view.width.toDouble(), view.height.toDouble()),
                    alpha = 1f, isHidden = false,
                    accessibilityIdentifier = null, accessibilityLabel = null,
                    text = frameworkHintText(hint.name, hint.packageName, collectorAttached = collector != null),
                    // 盲区占位节点，不是真实控件：状态一律未采集（314 §3.1）。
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
                    source = hint.name.lowercase(), virtual = true,
                    subitems = emptyList(),
                ))
            }
            FrameworkChildStrategy.NATIVE -> if (view is ViewGroup) {
                (0 until view.childCount).map { index ->
                    deadline?.throwIfCancelled("traversal")
                    displayItem(
                        view.getChildAt(index),
                        capture = capture,
                        deadline = deadline,
                        minimal = minimal,
                        ivarTraces = ivarTraces,
                    )
                }
            } else {
                emptyList()
            }
        }

        val isScrollView = view is ScrollView || view is HorizontalScrollView
            || view.javaClass.name.contains("RecyclerView")
        val scrollDir = if (isScrollView) {
            when (view) {
                is HorizontalScrollView -> "horizontal"
                is ScrollView -> "vertical"
                else -> "vertical"
            }
        } else null

        val scrollViewV = view as? ScrollView
        val hScrollView = view as? HorizontalScrollView
        val isRoot = view.parent == null || view.parent === view.rootView

        val textLineHeight = tv?.lineHeight?.let { round2(it / density) }
        val textLineSpacing = tv?.lineSpacingExtra?.takeIf { it != 0f }?.let { round2(it / density) }
        val textLineCount = tv?.lineCount
        val textTruncated = tv?.layout?.let { layout ->
            (0 until layout.lineCount).any { line -> layout.getEllipsisCount(line) > 0 }
        }
        val textIB = tv?.layout?.let { layout ->
            val tvLocation = IntArray(2)
            tv.getLocationOnScreen(tvLocation)
            val lineTop = layout.getLineTop(0)
            val lineBottom = layout.getLineBottom(layout.lineCount - 1)
            val lineLeft = (0 until layout.lineCount).minOfOrNull { layout.getLineLeft(it) } ?: 0f
            val lineRight = (0 until layout.lineCount).maxOfOrNull { layout.getLineRight(it) } ?: 0f
            val absX = tvLocation[0] + tv.paddingLeft + lineLeft
            val absY = tvLocation[1] + tv.paddingTop + lineTop
            // 与 frame 同为屏幕像素：宿主按 screenScale 把两者一起换成 dp（WebView 那条腿在 scaleCollectorItem 里
            // 同样换成像素）。这里过去先除了一次 density，宿主再除一次，文字框整体缩到 1/density、贴向左上角。
            floatArrayOf(
                round2(absX),
                absY.toFloat(),
                round2(lineRight - lineLeft),
                (lineBottom - lineTop).toFloat(),
            )
        }

        val clipChildren = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP && view.clipToOutline -> true
            view is ViewGroup -> (view.clipChildren || view.clipToPadding).takeIf { it }
            else -> null
        }

        val scrollOx = view.scrollX.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }
        val scrollOy = view.scrollY.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }

        val contentW: Float?
        val contentH: Float?
        if (scrollViewV != null && scrollViewV.childCount > 0) {
            contentW = round2(scrollViewV.getChildAt(0).width.toFloat() / density)
            contentH = round2(scrollViewV.getChildAt(0).height.toFloat() / density)
        } else if (hScrollView != null && hScrollView.childCount > 0) {
            contentW = round2(hScrollView.getChildAt(0).width.toFloat() / density)
            contentH = round2(hScrollView.getChildAt(0).height.toFloat() / density)
        } else {
            contentW = null
            contentH = null
        }

        // planning/290 Phase 2 —— 每个 View 都有 padding，不只滚动容器（下面 contentInset*
        // 那组只覆盖 ScrollView，是"拿 padding 当 inset 用"，两者语义不同，各报各的）。
        // 零值省略上报，跟本文件其余字段一致；四边全 0 的视图一个字段都不发，
        // 网关侧据此判定整圈缺席。
        val padT = view.paddingTop.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }
        val padL = view.paddingLeft.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }
        val padB = view.paddingBottom.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }
        val padR = view.paddingRight.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }

        // margin 不是 View 自己的属性，它挂在**父容器的 LayoutParams** 上，而且只有
        // MarginLayoutParams 的子类才有（裸 ViewGroup.LayoutParams 没有）。拿不到时留 null，
        // 消费方会显示「未采集」而不是 0 —— 0 会被读成「贴着父边」。
        val mlp = view.layoutParams as? android.view.ViewGroup.MarginLayoutParams
        val marT = mlp?.topMargin?.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }
        val marL = mlp?.leftMargin?.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }
        val marB = mlp?.bottomMargin?.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }
        val marR = mlp?.rightMargin?.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }

        val contentInsetT = (scrollViewV ?: hScrollView)?.paddingTop?.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }
        val contentInsetL = (scrollViewV ?: hScrollView)?.paddingLeft?.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }
        val contentInsetB = (scrollViewV ?: hScrollView)?.paddingBottom?.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }
        val contentInsetR = (scrollViewV ?: hScrollView)?.paddingRight?.takeIf { it != 0 }?.let { round2(it.toFloat() / density) }

        val safeAreaVals = if (isRoot && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            view.rootWindowInsets?.getInsets(android.view.WindowInsets.Type.systemBars())?.let {
                floatArrayOf(round2(it.top / density), round2(it.right / density), round2(it.bottom / density), round2(it.left / density))
            }
        } else if (isRoot && Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            @Suppress("DEPRECATION")
            view.rootWindowInsets?.let {
                floatArrayOf(
                    round2(it.systemWindowInsetTop / density),
                    round2(it.systemWindowInsetRight / density),
                    round2(it.systemWindowInsetBottom / density),
                    round2(it.systemWindowInsetLeft / density),
                )
            }
        } else null

        deadline?.throwIfCancelled("traversal")
        val associatedData = if (minimal) null else capture?.query(view)
        deadline?.throwIfCancelled("traversal")
        val customDrawRegistered = !minimal
            && frameworkStrategy == FrameworkChildStrategy.NATIVE
            && com.facet.sdk.draw.CustomDrawRegistry.matches(view)
        val customDraw = if (customDrawRegistered) {
            com.facet.sdk.draw.CustomDrawExtractor.extract(view)
        } else {
            com.facet.sdk.draw.CustomDrawRecording.EMPTY
        }
        val customDrawOps = customDraw.ops
        deadline?.throwIfCancelled("traversal")
        val subitems = children + if (minimal || frameworkStrategy != FrameworkChildStrategy.NATIVE) emptyList() else buildDrawItems(view, customDrawOps, customDraw.uniformErasedRadiusPx)
        // 这个 View 的绘制内容是否由别的 collector 独立采走（WebView → DOM 场景）。
        // 采一次，绘制证据与 domEvidence 共用，别让宿主把整份 DOM 序列化做两遍。
        val dom = if (minimal) null else collector?.domEvidence(view)
        // 完整快照里的标准 Drawable 只解析一次：既保留 paintEvidence，也把能严格归约为
        // 单一实色的包装背景（StateList/Inset/Layer）投影回通用 style.backgroundColor。
        // 渐变、多层或不确定证据仍只留在 paintEvidence，不能拿首色冒充背景色。
        val paintEvidence = if (minimal) null else AndroidPaintCollector.collect(
            view,
            subitems.map { it.oid },
            location,
            dom != null,
        )
        return DisplayItem(
            cls = view.javaClass.name,
            oid = System.identityHashCode(view),
            frame = RectPayload(x = location[0].toDouble(), y = location[1].toDouble(), width = view.width.toDouble(), height = view.height.toDouble()),
            bounds = RectPayload(x = 0.0, y = 0.0, width = view.width.toDouble(), height = view.height.toDouble()),
            alpha = round2(view.alpha),
            isHidden = view.visibility != View.VISIBLE,
            accessibilityIdentifier = resourceEntryName(view),
            accessibilityLabel = semantics.accessibilityLabel,
            text = semantics.text,
            click = view.isClickable,
            longClick = view.isLongClickable,
            enabled = view.isEnabled,
            selected = view.isSelected,
            checked = (view as? Checkable)?.isChecked,
            focused = view.isFocused,
            focusable = view.isFocusable,
            editable = (view as? EditText)?.let { it.keyListener != null },
            placeholder = (view as? EditText)?.hint?.toString(),
            scrollable = isScrollView,
            scrollDirection = scrollDir,
            value = if (view is EditText) semantics.text.orEmpty() else extractRangeValue(view),
            backgroundColor = extractBackgroundColor(view)
                ?: paintEvidence?.background?.let { solidBackgroundColor(it) },
            cornerRadius = AndroidCornerRadiusExtractor.extract(
                view = view,
                density = density,
                recordedDrawOps = customDrawOps,
                allowImageDrawProbe = !minimal && !customDrawRegistered,
            )?.let { round2(it) },
            textColor = tv?.currentTextColor?.let { colorToHex(it) },
            textSize = tv?.textSize?.let { round2(it / density) },
            textFont = tv?.typeface?.let { fontFamilyName(it) },
            textWeight = tv?.typeface?.let { fontWeight(it) },
            textMaxLines = tv?.maxLines?.takeIf { it < Int.MAX_VALUE },
            textAlignment = tv?.let { textAlignmentName(it) },
            lineHeight = textLineHeight,
            lineSpacing = textLineSpacing,
            lineCount = textLineCount,
            truncated = textTruncated,
            textInnerBoundsX = textIB?.get(0),
            textInnerBoundsY = textIB?.get(1),
            textInnerBoundsW = textIB?.get(2),
            textInnerBoundsH = textIB?.get(3),
            clipsToBounds = clipChildren,
            scrollOffsetX = scrollOx,
            scrollOffsetY = scrollOy,
            contentWidth = contentW,
            contentHeight = contentH,
            contentInsetTop = contentInsetT,
            contentInsetLeft = contentInsetL,
            contentInsetBottom = contentInsetB,
            contentInsetRight = contentInsetR,
            safeAreaTop = safeAreaVals?.get(0),
            safeAreaLeft = safeAreaVals?.get(3),
            safeAreaBottom = safeAreaVals?.get(2),
            safeAreaRight = safeAreaVals?.get(1),
            paddingTop = padT,
            paddingLeft = padL,
            paddingBottom = padB,
            paddingRight = padR,
            marginTop = marT,
            marginLeft = marL,
            marginBottom = marB,
            marginRight = marR,
            elevation = view.elevation.takeIf { it > 0f }?.let { round2(it / density) },
            rotation = view.rotation.takeIf { it != 0f }?.let { round2(it) },
            scaleX = view.scaleX.takeIf { it != 1f }?.let { round2(it) },
            scaleY = view.scaleY.takeIf { it != 1f }?.let { round2(it) },
            borderWidth = extractBorderWidth(view, density)?.let { round2(it) },
            borderColor = extractBorderColor(view),
            classChain = buildClassChain(view),
            hostViewController = findHostFragment(view),
            ivarTraces = ivarTraces?.tracesFor(view),
            associatedData = associatedData?.categories,
            associatedDataScope = associatedData?.scope?.wireValue,
            representedAsKeyWindow = representedAsKeyWindow,
            windowLevel = windowLevel,
            paintEvidence = paintEvidence,
            domEvidence = dom,
            renderEvidence = if (minimal) null else collector?.renderEvidence(view),
            touchDispatch = if (minimal) null else com.facet.sdk.paint.AndroidTouchCollector.collect(view, subitems.map { it.oid }, location),
            subitems = subitems,
        )
    }

    /**
     * 自定义绘制内容：清单（[CustomDrawRegistry]）内的 View 类，用录制 Canvas 采集其
     * onDraw 里的 drawText/drawBitmap/drawRect/drawRoundRect，映射为 virtual 子 DisplayItem 挂到该 view 下。
     * 未注册的 View 走零成本短路。必须在主线程调用（内部 view.draw），由 displayItem 保证。
     */
    private fun buildDrawItems(view: View, ops: List<com.facet.sdk.draw.DrawOp>, erasedRadiusPx: Float? = null): List<DisplayItem> {
        if (ops.isEmpty()) return emptyList()

        val location = IntArray(2)
        view.getLocationOnScreen(location)
        val density = hostDensity()
        // View 用 clipToOutline 裁成圆角、或画完再把四角擦成圆弧时，铺满整个 View 的那一笔（海报本身）画出来就是这个圆角
        val clipRadiusPx = AndroidCornerRadiusExtractor.clippedOutlineRadiusPx(view) ?: erasedRadiusPx
        return ops.mapIndexed { index, op ->
            val absX = (location[0] + op.bounds[0]).toDouble()
            val absY = (location[1] + op.bounds[1]).toDouble()
            val w = (op.bounds[2] - op.bounds[0]).toDouble()
            val h = (op.bounds[3] - op.bounds[1]).toDouble()
            val clipped = clipRadiusPx?.takeIf { com.facet.sdk.draw.coversView(op.bounds, view.width, view.height) }
            drawItem(op, oid = 31 * System.identityHashCode(view) + index, absX = absX, absY = absY, w = w, h = h, density = density, clipRadiusPx = clipped)
        }
    }

    private fun drawItem(
        op: com.facet.sdk.draw.DrawOp,
        oid: Int, absX: Double, absY: Double, w: Double, h: Double, density: Float,
        clipRadiusPx: Float? = null,
    ): DisplayItem {
        val cls: String
        var text: String? = null
        var textColor: String? = null
        var textSize: Float? = null
        var backgroundColor: String? = null
        var cornerRadius: Float? = null
        var borderColor: String? = null
        var borderWidth: Float? = null
        when (op) {
            is com.facet.sdk.draw.DrawOp.Text -> {
                cls = "_DrawText"
                text = if (op.text.length > 200) op.text.substring(0, 200) else op.text
                textColor = colorToHex(op.color)
                textSize = round2(op.textSizePx / density)
            }
            is com.facet.sdk.draw.DrawOp.Bitmap -> {
                cls = "_DrawBitmap"
                if (android.graphics.Color.alpha(op.sampleColor) > 0) {
                    backgroundColor = colorToHex(op.sampleColor)
                }
            }
            is com.facet.sdk.draw.DrawOp.Rect -> {
                cls = "_DrawRect"
                if (op.style == "stroke") {
                    borderColor = colorToHex(op.color)
                    borderWidth = round2(op.strokeWidth / density)
                } else {
                    backgroundColor = colorToHex(op.color)
                }
            }
            is com.facet.sdk.draw.DrawOp.RoundRect -> {
                cls = "_DrawRoundRect"
                cornerRadius = com.facet.sdk.draw.uniformCornerRadiusPx(listOf(op.radiusX, op.radiusY))
                    ?.let { round2(it / density) }
                if (op.style == "stroke") {
                    borderColor = colorToHex(op.color)
                    borderWidth = round2(op.strokeWidth / density)
                } else {
                    backgroundColor = colorToHex(op.color)
                }
            }
        }
        return DisplayItem(
            cls = cls,
            oid = oid,
            frame = com.facet.sdk.transport.RectPayload(x = absX, y = absY, width = w, height = h),
            bounds = com.facet.sdk.transport.RectPayload(x = 0.0, y = 0.0, width = w, height = h),
            alpha = 1f, isHidden = false,
            accessibilityIdentifier = null, accessibilityLabel = null, text = text,
            // 自绘虚拟节点（_DrawText / _DrawRect）代表的是 canvas 上的一笔绘制，
            // 没有可观测的交互状态（314 §3.1）。
            click = null, longClick = null, enabled = null, selected = null, focused = null,
            scrollable = null, scrollDirection = null, backgroundColor = backgroundColor,
            cornerRadius = cornerRadius ?: clipRadiusPx?.let { round2(it / density) },
            textColor = textColor, textSize = textSize, textFont = null, textWeight = null, textMaxLines = null,
            textAlignment = null, lineHeight = null, lineSpacing = null, lineCount = null, truncated = null,
            textInnerBoundsX = null, textInnerBoundsY = null, textInnerBoundsW = null, textInnerBoundsH = null,
            clipsToBounds = null, scrollOffsetX = null, scrollOffsetY = null, contentWidth = null, contentHeight = null,
            contentInsetTop = null, contentInsetLeft = null, contentInsetBottom = null, contentInsetRight = null,
            safeAreaTop = null, safeAreaLeft = null, safeAreaBottom = null, safeAreaRight = null,
            elevation = null, rotation = null, scaleX = null, scaleY = null, borderWidth = borderWidth, borderColor = borderColor,
            classChain = null, hostViewController = null,
            source = "customdraw", virtual = true,
            subitems = emptyList(),
        )
    }

    private fun extractBackgroundColor(view: View): String? {
        val bg = view.background ?: return null
        return when (bg) {
            is ColorDrawable -> colorToHex(bg.color)
            is GradientDrawable -> {
                try {
                    if (Build.VERSION.SDK_INT >= 24) {
                        bg.color?.let { colorToHex(it.getColorForState(bg.state, it.defaultColor)) }
                    } else null
                } catch (_: Exception) { null }
            }
            else -> null
        }
    }

    private fun extractBorderWidth(view: View, density: Float): Float? {
        val bg = view.background as? GradientDrawable ?: return null
        return try {
            if (Build.VERSION.SDK_INT >= 29) {
                val field = GradientDrawable::class.java.getDeclaredField("mStrokePaint")
                field.isAccessible = true
                val paint = field.get(bg) as? Paint ?: return null
                val w = paint.strokeWidth
                if (w > 0f) w / density else null
            } else null
        } catch (_: Exception) { null }
    }

    private fun extractBorderColor(view: View): String? {
        val bg = view.background as? GradientDrawable ?: return null
        return try {
            if (Build.VERSION.SDK_INT >= 29) {
                val field = GradientDrawable::class.java.getDeclaredField("mStrokePaint")
                field.isAccessible = true
                val paint = field.get(bg) as? Paint ?: return null
                if (paint.strokeWidth > 0f) colorToHex(paint.color) else null
            } else null
        } catch (_: Exception) { null }
    }

    private fun round2(v: Float): Float = Math.round(v * 100f) / 100f
    private fun round2(v: Double): Double = Math.round(v * 100.0) / 100.0

    private fun colorToHex(color: Int): String {
        return String.format("#%08X", color)
    }

    private fun fontFamilyName(typeface: Typeface): String {
        return when {
            typeface == Typeface.DEFAULT -> "sans-serif"
            typeface == Typeface.SERIF -> "serif"
            typeface == Typeface.MONOSPACE -> "monospace"
            else -> "sans-serif"
        }
    }

    private fun fontWeight(typeface: Typeface): Int {
        if (Build.VERSION.SDK_INT >= 28) {
            return typeface.weight
        }
        return if (typeface.isBold) 700 else 400
    }

    private fun textAlignmentName(tv: TextView): String? {
        val gravity = tv.gravity and Gravity.HORIZONTAL_GRAVITY_MASK
        return when (gravity) {
            Gravity.LEFT, Gravity.START -> "left"
            Gravity.CENTER_HORIZONTAL -> "center"
            Gravity.RIGHT, Gravity.END -> "right"
            else -> null
        }
    }

    private fun buildClassChain(view: View): List<String> {
        val chain = mutableListOf<String>()
        var cls: Class<*>? = view.javaClass
        while (cls != null && cls != Object::class.java) {
            chain.add(cls.name)
            cls = cls.superclass
        }
        return chain
    }

    private fun findHostFragment(view: View): String? {
        return try {
            val activity = ActivityTracker.currentActivity() ?: return null
            val fmClass = Class.forName("androidx.fragment.app.FragmentActivity")
            if (!fmClass.isInstance(activity)) return null
            val getFm = fmClass.getMethod("getSupportFragmentManager")
            val fm = getFm.invoke(activity) ?: return null
            val getFragments = fm.javaClass.getMethod("getFragments")
            @Suppress("UNCHECKED_CAST")
            val fragments = getFragments.invoke(fm) as? List<*> ?: return null
            for (fragment in fragments) {
                if (fragment == null) continue
                val getView = fragment.javaClass.getMethod("getView")
                val fragView = getView.invoke(fragment) as? View ?: continue
                if (fragView === view || isDescendantOf(view, fragView)) {
                    return fragment.javaClass.name
                }
            }
            null
        } catch (_: Exception) { null }
    }

    private fun isDescendantOf(child: View, parent: View?): Boolean {
        if (parent == null) return false
        var v: android.view.ViewParent? = child.parent
        while (v != null) {
            if (v === parent) return true
            v = v.parent
        }
        return false
    }

    private fun resourceEntryName(view: View): String? {
        if (view.id == View.NO_ID) return null
        return try {
            view.resources.getResourceEntryName(view.id)
        } catch (_: Exception) {
            null
        }
    }

    private fun inputRootForCommand(
        roots: List<WindowRootSnapshot>,
        kind: String,
        command: org.json.JSONObject,
    ): View? {
        if (roots.isEmpty()) return null
        return when (kind) {
            "tap", "doubleTap", "longPress", "touchBegan", "touchMoved", "touchEnded" ->
                topmostRootAt(roots, command.optFloat("x"), command.optFloat("y"))
            "swipe" ->
                topmostRootAt(roots, command.optFloat("fromX"), command.optFloat("fromY"))
            "text", "key" ->
                roots.asReversed().firstOrNull { it.root.findFocus() != null }?.root
                    ?: roots.firstOrNull { it.representedAsKeyWindow }?.root
                    ?: roots.first().root
            else -> roots.firstOrNull { it.representedAsKeyWindow }?.root ?: roots.first().root
        }
    }

    private fun topmostRootAt(roots: List<WindowRootSnapshot>, screenX: Float, screenY: Float): View? {
        return roots
            .sortedByDescending { it.level }
            .firstOrNull { findTopmostViewAt(it.root, screenX, screenY) != null }
            ?.root
    }

    private fun inputGuardTarget(root: View, kind: String, command: org.json.JSONObject): View? =
        when (kind) {
            "tap", "doubleTap", "longPress", "touchBegan", "touchMoved", "touchEnded" ->
                findTopmostViewAt(root, command.optFloat("x"), command.optFloat("y"))
            "swipe" ->
                findTopmostViewAt(root, command.optFloat("fromX"), command.optFloat("fromY"))
            "text", "key" ->
                root.findFocus()
            else -> null
        }

    private fun findTopmostViewAt(root: View, screenX: Float, screenY: Float): View? {
        val density = hostDensity()
        return findTopmostViewAtPx(root, screenX * density, screenY * density)
    }

    private fun findTopmostViewAtPx(view: View, screenX: Float, screenY: Float): View? {
        if (!viewCanReceivePointer(view)) return null
        val location = IntArray(2)
        view.getLocationOnScreen(location)
        val left = location[0].toFloat()
        val top = location[1].toFloat()
        val right = left + view.width
        val bottom = top + view.height
        if (screenX < left || screenX > right || screenY < top || screenY > bottom) {
            return null
        }
        if (view is ViewGroup) {
            for (index in view.childCount - 1 downTo 0) {
                val found = findTopmostViewAtPx(view.getChildAt(index), screenX, screenY)
                if (found != null) return found
            }
        }
        return view
    }

    private fun viewCanReceivePointer(view: View): Boolean =
        !isSdkOverlay(view) &&
            view.visibility == View.VISIBLE &&
            view.isShown &&
            view.alpha > 0f &&
            view.width > 0 &&
            view.height > 0

    private fun isSdkOverlay(view: View): Boolean =
        view is SelectHighlightView ||
            view is TouchIndicatorView ||
            view is TouchTrailView ||
            view is TimestampOverlayView

    private fun findViewByRuntimeId(root: View, runtimeId: String): View? {
        val oid = Regex("^@(?:ios|android)-(\\d+)$")
            .find(runtimeId)
            ?.groupValues
            ?.getOrNull(1)
            ?.toIntOrNull()
            ?: return null
        return findViewByOid(root, oid)
    }

    private fun findViewByRuntimeId(roots: List<WindowRootSnapshot>, runtimeId: String): View? {
        for (window in roots.sortedByDescending { it.level }) {
            val found = findViewByRuntimeId(window.root, runtimeId)
            if (found != null) return found
        }
        return null
    }

    private fun runtimeNodeIdentity(view: View): RuntimeNodeIdentity {
        val semantics = separateViewTextSemantics(
            text = (view as? TextView)?.text,
            contentDescription = view.contentDescription,
        )
        return RuntimeNodeIdentity(
            runtimeId = runtimeId(view),
            className = view.javaClass.name,
            frame = logicalHitFrame(view),
            accessibilityId = resourceEntryName(view),
            text = semantics.text,
        )
    }

    private fun logicalHitFrame(view: View): HitFramePayload {
        val location = IntArray(2)
        view.getLocationOnScreen(location)
        val density = hostDensity()
        return HitFramePayload(
            x = round2(location[0].toDouble() / density),
            y = round2(location[1].toDouble() / density),
            w = round2(view.width.toDouble() / density),
            h = round2(view.height.toDouble() / density),
        )
    }

    /**
     * tap 的派发策略（planning/301 §9.6）。
     *
     * **这个决定此前是 `expectedRuntimeId` 的副作用**：带守卫 → `expectedTarget` 非空 →
     * 走 `performClick()`；不带守卫 → 走坐标。于是"开启守卫"顺带改变了**怎么点**，
     * 而不只是"校验点没点对" —— 2026-09-04 真机上因此吃了一次亏：那个 TV App 的按钮
     * `performClick()` 返回 true 但什么都不做（动作绑在焦点/按键上），坐标路径反而有效。
     * 结果是**开了守卫的 tap 反而失效**，比守卫空转严重。
     *
     * 策略是显式输入，与守卫无关。AUTO 对普通按钮使用语义点击，对文本编辑器
     * 使用触摸流程，让平台完成聚焦、光标放置和软键盘显示。
     */
    internal enum class TapStrategy { AUTO, COORDINATE, SEMANTIC }

    private fun dispatchTap(
        root: View,
        screenX: Float,
        screenY: Float,
        semanticTarget: View? = null,
        strategy: TapStrategy = TapStrategy.AUTO,
    ): Boolean {
        // Prefer Android's semantic click for a clickable View: some OEM builds accept
        // injected DecorView MotionEvents but do not deliver them to Material navigation
        // items. Coordinate-only operations and non-clickable custom views keep the touch path.
        // doubleTap/longPress deliberately stay on the coordinate path even with a semantic
        // target: two performClick() calls are two single clicks, not a double-tap gesture —
        // those targets detect gestures inside the touch pipeline (GestureDetector), which
        // performClick() never reaches.
        if (semanticTarget != null
            && shouldUseSemanticClick(strategy, semanticTarget.isEnabled, semanticTarget.isClickable,
                semanticTarget is EditText || semanticTarget.onCheckIsTextEditor())) {
            return semanticTarget.performClick()
        }
        val local = rootLocalPoint(root, screenX, screenY)
        val downTime = SystemClock.uptimeMillis()
        // 只看 DOWN：没有 handler 的树上 UP 本来就常返回 false，拿它当判据会把正常路径也判失败。
        val consumed = dispatchTouch(root, MotionEvent.ACTION_DOWN, downTime, downTime, local.first, local.second)
        dispatchTouch(root, MotionEvent.ACTION_UP, downTime, SystemClock.uptimeMillis(), local.first, local.second)
        return consumed
    }

    private fun dispatchDoubleTap(root: View, screenX: Float, screenY: Float, intervalMs: Long): Boolean {
        val first = dispatchTap(root, screenX, screenY)
        Thread.sleep(intervalMs.coerceIn(20L, 240L))
        val second = dispatchTap(root, screenX, screenY)
        return first && second
    }

    private fun dispatchLongPress(root: View, screenX: Float, screenY: Float, durationMs: Long): Boolean {
        val local = rootLocalPoint(root, screenX, screenY)
        val downTime = SystemClock.uptimeMillis()
        val consumed = dispatchTouch(root, MotionEvent.ACTION_DOWN, downTime, downTime, local.first, local.second)
        Thread.sleep(durationMs.coerceIn(50L, 5_000L))
        dispatchTouch(root, MotionEvent.ACTION_UP, downTime, SystemClock.uptimeMillis(), local.first, local.second)
        return consumed
    }

    private fun dispatchSwipe(root: View, command: org.json.JSONObject): Boolean {
        val from = rootLocalPoint(root, command.optFloat("fromX"), command.optFloat("fromY"))
        val to = rootLocalPoint(root, command.optFloat("toX"), command.optFloat("toY"))
        val durationMs = command.optLong("durationMs", 250L).coerceIn(50L, 5_000L)
        val steps = command.optInt("steps", 0).let {
            if (it > 0) it.coerceIn(2, 240) else (durationMs / 16L).toInt().coerceIn(2, 240)
        }
        val downTime = SystemClock.uptimeMillis()
        val consumed = dispatchTouch(root, MotionEvent.ACTION_DOWN, downTime, downTime, from.first, from.second)
        for (step in 1 until steps) {
            val ratio = step.toFloat() / steps.toFloat()
            val x = from.first + (to.first - from.first) * ratio
            val y = from.second + (to.second - from.second) * ratio
            Thread.sleep((durationMs / steps).coerceAtLeast(1L))
            dispatchTouch(root, MotionEvent.ACTION_MOVE, downTime, SystemClock.uptimeMillis(), x, y)
        }
        val holdAtEndMs = command.optLong("holdAtEndMs", 0L).coerceIn(0L, 3_000L)
        if (holdAtEndMs > 0) Thread.sleep(holdAtEndMs)
        dispatchTouch(root, MotionEvent.ACTION_UP, downTime, SystemClock.uptimeMillis(), to.first, to.second)
        return consumed
    }

    private fun dispatchStreamingTouchBegan(root: View, command: org.json.JSONObject): Boolean {
        val touchId = command.optString("touchId", "0")
        val local = rootLocalPoint(root, command.optFloat("x"), command.optFloat("y"))
        val downTime = SystemClock.uptimeMillis()
        streamingTouches[touchId] = StreamingTouchState(downTime = downTime)
        return dispatchTouch(root, MotionEvent.ACTION_DOWN, downTime, downTime, local.first, local.second)
    }

    private fun dispatchStreamingTouchMoved(root: View, command: org.json.JSONObject): Boolean {
        val touchId = command.optString("touchId", "0")
        val state = streamingTouches[touchId] ?: return false
        val local = rootLocalPoint(root, command.optFloat("x"), command.optFloat("y"))
        return dispatchTouch(root, MotionEvent.ACTION_MOVE, state.downTime, SystemClock.uptimeMillis(), local.first, local.second)
    }

    private fun dispatchStreamingTouchEnded(root: View, command: org.json.JSONObject): Boolean {
        val touchId = command.optString("touchId", "0")
        val state = streamingTouches.remove(touchId) ?: return false
        val local = rootLocalPoint(root, command.optFloat("x"), command.optFloat("y"))
        return dispatchTouch(root, MotionEvent.ACTION_UP, state.downTime, SystemClock.uptimeMillis(), local.first, local.second)
    }

    private fun runOnInputHandler(handler: Handler, block: () -> Boolean): Boolean {
        val invoke = {
            try { block() } catch (error: Throwable) {
                Log.w("FacetSDK", "InputConnection rejected text", error)
                false
            }
        }
        if (Looper.myLooper() == handler.looper) return invoke()
        // Socket requests run off UI. Never block UI waiting for an IME that may call back to UI.
        if (Looper.myLooper() == Looper.getMainLooper()) return false
        val result = AtomicBoolean(false)
        val pending = AtomicBoolean(true)
        val latch = CountDownLatch(1)
        val task = Runnable {
            try {
                if (pending.compareAndSet(true, false)) result.set(invoke())
            } finally { latch.countDown() }
        }
        if (!handler.post(task)) return false
        if (!latch.await(2_000L, TimeUnit.MILLISECONDS)) {
            pending.set(false)
            handler.removeCallbacks(task)
            return false
        }
        return result.get()
    }

    private fun dismissKeyboard(root: View): Boolean {
        val imm = root.context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
            ?: return false
        val focused = root.findFocus()
        val token = focused?.windowToken ?: root.windowToken
        val hidden = imm.hideSoftInputFromWindow(token, 0)
        focused?.clearFocus()
        // hideSoftInputFromWindow 在键盘本就未显示时返回 false;此处 clearFocus 已执行,视作成功。
        return hidden || focused != null
    }

    private fun dispatchKey(root: View, key: String): Boolean {
        // 方向键（protocol INPUT_KEY_NAMES 已含 dpad*）：ViewRootImpl 的焦点移动
        // 语义（view 树先消费，未消费则 focusSearch + requestFocus）在进程内
        // dispatchKeyEvent 不可达，用公开 API 等价复刻，见 dispatchDirectionKey。
        // 301 真机实测（MagicBox + 帧享）：内容区→Tab 栏→顶栏按钮跨容器导航可达。
        when (key) {
            "dpadUp" -> return dispatchDirectionKey(root, KeyEvent.KEYCODE_DPAD_UP, View.FOCUS_UP).moved
            "dpadDown" -> return dispatchDirectionKey(root, KeyEvent.KEYCODE_DPAD_DOWN, View.FOCUS_DOWN).moved
            "dpadLeft" -> return dispatchDirectionKey(root, KeyEvent.KEYCODE_DPAD_LEFT, View.FOCUS_LEFT).moved
            "dpadRight" -> return dispatchDirectionKey(root, KeyEvent.KEYCODE_DPAD_RIGHT, View.FOCUS_RIGHT).moved
        }
        val keyCode = keyCodeForName(key) ?: return false
        val downTime = SystemClock.uptimeMillis()
        // 同 dispatchTouch：以前无条件 true，按下一个没人处理的键与真的翻页在回执上同形。
        val consumed = root.dispatchKeyEvent(KeyEvent(downTime, downTime, KeyEvent.ACTION_DOWN, keyCode, 0))
        root.dispatchKeyEvent(KeyEvent(downTime, SystemClock.uptimeMillis(), KeyEvent.ACTION_UP, keyCode, 0))
        return consumed
    }

    /**
     * TV 遥控器方向键：焦点移动。ViewRootImpl 对方向键的语义是
     * 「view 树先消费；未消费则 focused.focusSearch(direction) + requestFocus」，
     * 进程内 dispatchKeyEvent 够不着 ViewRootImpl 这段，这里用公开 API 等价复刻
     * （focusSearch 沿真实 view 树上行，接入方容器——如 Raptor FocusRootLayout——
     * 的焦点算法自然参与）。全公开 API，无隐藏方法、无窗口状态修改；
     * 触屏设备/已是目标焦点的场景自然 no-op。
     *
     * 双策略：先走 view 树链上的 focusSearch（尊重接入方焦点策略——Raptor 列表的
     * 滚动/边缘语义），被列表策略拦截（返回 null/自身）时用框架级全树 FocusFinder
     * 兜底——自动化需要跨容器逃逸能力（如内容区首行向上逃到顶栏/Tab）。
     * 真机实测：MagicBox + 帧享首页，内容卡片→Tab 栏→顶栏按钮跨容器导航可达。
     */
    /**
     * 一次方向键的结果。`viaFocusFinder` = 走了**框架级全树兜底**，
     * 也就是绕过了接入方容器的焦点策略 —— 那一步**真实用户按遥控器到不了**。
     * 必须报出去：否则用例会在用户走不通的路上变绿，而这正是 301 一整条线要防的事。
     */
    private data class DirectionOutcome(val moved: Boolean, val viaFocusFinder: Boolean = false)

    private fun dispatchDirectionKey(root: View, keyCode: Int, direction: Int): DirectionOutcome {
        val downTime = SystemClock.uptimeMillis()
        // **DOWN 与 UP 必须成对**。原来消费掉 DOWN 就直接 return，UP 永远不发 ——
        // App 眼里这个键一直按着没松：跟踪按键状态的 view（onKeyUp、startTracking 的长按检测）
        // 会卡住，leanback 列表的「按住加速滚动」正是靠这个。同文件 `dispatchKey` 一直是成对的。
        val consumed = root.dispatchKeyEvent(KeyEvent(downTime, downTime, KeyEvent.ACTION_DOWN, keyCode, 0))
        root.dispatchKeyEvent(KeyEvent(downTime, SystemClock.uptimeMillis(), KeyEvent.ACTION_UP, keyCode, 0))
        if (consumed) return DirectionOutcome(moved = true)
        val focused = root.findFocus() ?: return DirectionOutcome(moved = false)
        var viaFocusFinder = false
        var next = focused.focusSearch(direction)
        if (next == null || next === focused) {
            val viewRoot = root as? ViewGroup
            if (viewRoot != null) {
                next = android.view.FocusFinder.getInstance().findNextFocus(viewRoot, focused, direction)
                viaFocusFinder = next != null && next !== focused
            }
        }
        if (next == null || next === focused) {
            Log.d("FacetSDK", "direction key " + keyCode + ": no focusable target from "
                + focused.javaClass.simpleName)
            return DirectionOutcome(moved = false)
        }
        val moved = next.requestFocus(direction)
        Log.d("FacetSDK", "direction key " + keyCode + ": " + focused.javaClass.simpleName
            + " -> " + next.javaClass.simpleName + " moved=" + moved + " viaFocusFinder=" + viaFocusFinder)
        return DirectionOutcome(moved = moved, viaFocusFinder = moved && viaFocusFinder)
    }

    /**
     * TV 遥控器导航原语：把焦点从当前位置导航到 `runtimeId` 指名的 view
     * （寻址为什么用 runtimeId 而不是 contentDescription，见函数体开头）。
     * 闭环复刻真实遥控器用户行为：
     * 每步「方向键派发（dispatchDirectionKey）→ 重读焦点 → 按目标相对位置
     * 选下一方向」，垂直优先（TV 页面为横向 band 堆叠，先进入目标纵向带）。
     *
     * 到达即停（不派发 OK —— 确认由调用方用 inputCommand key=dpadCenter 决定）。
     * 目标未布局（RecyclerView 离屏项不在树上）时返回失败——调用方可先派发
     * dpadDown 使列表滚动加载后再试。触屏设备/目标已是焦点 → 立即成功。
     * 全程公开 API（dispatchKeyEvent/focusSearch/requestFocus），无窗口状态修改。
     */
    private fun handleFocusNavigate(params: JSONObject?): JSONObject {
        /*
         * 寻址用 **runtimeId**，不是 contentDescription（planning/301 §10.2）。
         *
         * 第一版按 `label`（contentDescription）在端上遍历找。那是**第二条寻址通道**：
         * 只对愿意设 contentDescription 的 App 有效，而那正是 267 记的「使用者自造锚点通道」
         * （帧享的 `zr:*`）—— 把它写进协议等于把 workaround 封成接口。
         *
         * 产品的寻址链是 selector → ref → runtimeId，守卫用的也是 `expectedRuntimeId`，
         * 端上早有 `findViewByRuntimeId`。server 侧已有完整的选择器解析（歧义、近似候选、
         * 上浮），端上再实现一遍就是把选择器引擎用 Kotlin 抄一份，然后两份慢慢分叉。
         * `zr:*` 照样能用 —— 它们被采成 accessibilityLabel，在 server 侧选得中。
         */
        val runtimeId = params?.optString("runtimeId", "").orEmpty()
        /*
         * 也接**坐标**（planning/301 §11：LiveView 的「TV force ok」）。
         *
         * 这不是在开第二条**语义**寻址通道（那正是上面反对 contentDescription 的理由）——
         * 坐标就是 LiveView 点击本身，守卫走的也是同一套端上 hit-test。
         * 而且用端上的 hit-test **比用 server 的树更准**：§9.10 在帧享那台上量到过
         * 两者不一致（leanback 回收中的 item 留在树里，坐标处其实是别人）。
         */
        val hasPoint = params?.has("x") == true && params.has("y")
        if (runtimeId.isEmpty() && !hasPoint) {
            return navigationFailure("focusNavigate requires runtimeId:string or x/y", 0, null)
        }
        val pointX = params?.optDouble("x", 0.0)?.toFloat() ?: 0f
        val pointY = params?.optDouble("y", 0.0)?.toFloat() ?: 0f
        val maxSteps = params?.optInt("maxSteps", 16)?.coerceIn(1, 64) ?: 16
        /*
         * 306 —— 分步进度（D9 双出口）：core 带了 `requestId` 才构造 reporter，每步既经
         * broadcastEvent 实时发 `operationProgress`，也累进 `progress` 随 ack 回去。
         * 旧 core 不带 requestId → reporter 为 null，下面所有 `progress?.step(...)` 都是空操作，
         * 回执形状与此前逐字节相同（301 §10.3 记过一次契约错配，这里必须 fail-soft）。
         */
        val progressRequestId = params?.optString("requestId", "")
            ?.takeIf { it.isNotEmpty() && it.length <= 128 && it.all { ch -> ch.code in 0x21..0x7e } }
        val progress = progressRequestId?.let { FocusProgressReporter(it, maxSteps) }
        fun finish(json: JSONObject): JSONObject = json.also { if (progress != null) it.put("progress", progress.array) }

        /*
         * **循环跑在调用线程上，每步只往主线程投一次短任务。**
         *
         * 原来是整个循环都在 `runOnMain` 里、并且每步 `Thread.sleep(150)`：
         * 既把主线程冻住（最多 64 步 ≈ 9.6s），又**自相矛盾** —— 下一步依赖的
         * 焦点滚动/动画正需要主线程去跑，睡在主线程上等于不让它们发生。
         * 现在等待落在 ws 线程上，主线程在两步之间是空的。
         */
        val seen = LinkedHashSet<String>()
        var steps = 0
        var lastFocused: JSONObject? = null
        var fallbackSteps = 0
        var transientRetries = 0
        var blockedRetries = 0
        var blockedDeadline = 0L
        /*
         * 306 §8 Q5 —— **总预算**。单步主线程 3s、settle 150ms、焦点未落位另有 10s 阻塞等待且不消耗步数，
         * 叠起来远超 core RPC 与 gateway 上游各自的 30s：端上还在第 5 步的阻塞等待里，core 已经超时返回了，
         * 用户拿到的是「超时」而不是端上真实卡在哪。预算到了就在端上先收口，如实报 time-budget-exhausted。
         * 最坏的超出 = 预算到点前刚开始的那一步（主线程 3s）+ 一次 settle，仍落在 30s 之内。
         */
        val budgetMs = focusNavigateBudgetMs(maxSteps)
        val deadline = SystemClock.uptimeMillis() + budgetMs
        while (steps < maxSteps) {
            if (SystemClock.uptimeMillis() >= deadline) {
                progress?.step(
                    "exhausted", "failed", attempt = steps + 1, reasonCode = "time-budget-exhausted",
                    detail = JSONObject().put("budgetMs", budgetMs).put("steps", steps).put("blockedRetries", blockedRetries),
                )
                return finish(
                    navigationFailureJson("time budget exhausted (" + budgetMs + "ms) after " + steps + " steps", steps, lastFocused),
                )
            }
            progress?.step("navigate-step", "started", attempt = steps + 1)
            val outcome = runOnMain(
                defaultValue = JSONObject().put("status", "timeout"),
                timeoutMs = 3_000L,
            ) { focusNavigateStep(runtimeId, hasPoint, pointX, pointY) }
            when (outcome.optString("status")) {
                "arrived" -> {
                    progress?.step(
                        "arrived", "succeeded", attempt = steps,
                        detail = JSONObject().put("focused", outcome.opt("focused")).put("steps", steps).put("focusFinderSteps", fallbackSteps),
                    )
                    return finish(
                        JSONObject()
                            .put("success", true)
                            .put("steps", steps)
                            .put("focused", outcome.opt("focused"))
                            .put("focusFinderSteps", fallbackSteps),
                    )
                }
                "failed" -> {
                    val error = outcome.optString("error")
                    /*
                     * hit-test 瞬态：焦点动画/光效恰好盖住目标坐标的瞬间，
                     * findTopmostViewAt 命中不可聚焦覆盖物 → 误报「no focusable target」。
                     * 等 settle 重试本步（不消耗步数），上限 2 次防死循环。
                     */
                    if (error.startsWith("no focusable target") && transientRetries < 2) {
                        transientRetries++
                        progress?.step(
                            "retry-transient", "succeeded", attempt = steps + 1,
                            detail = JSONObject().put("waitMs", FOCUS_SETTLE_MS * 2).put("retry", transientRetries).put("error", error),
                        )
                        Thread.sleep(FOCUS_SETTLE_MS * 2)
                        continue
                    }
                    /*
                     * 焦点延迟落位（帧享实测 2026-09-04：大卡片/设备卡顿/RecyclerView
                     * 滚动/弱网重排——按 UP 后页面卡几秒才落焦都有可能，立即读焦点读到
                     * 旧焦点，误判「focus did not move」）。等待窗用**时间预算**而非固定
                     * 次数：卡多久不可预知，预算 10s 内持续等待（退避 sleep 300ms 起步
                     * 封顶 1s），重跑本步=先读焦点（落位→arrived），没落位重派同方向键
                     * = 模拟用户连按；不消耗步数（焦点没动），超预算才如实 failed。
                     */
                    if (error.startsWith("focus did not move")) {
                        // 阻塞等待也不许越过总预算。
                        if (blockedDeadline == 0L) blockedDeadline = minOf(SystemClock.uptimeMillis() + 10_000L, deadline)
                        if (SystemClock.uptimeMillis() < blockedDeadline) {
                            val backoff = minOf(1_000L, 300L shl minOf(blockedRetries, 2))
                            blockedRetries++
                            progress?.step(
                                "retry-blocked", "succeeded", attempt = steps + 1,
                                detail = JSONObject().put("backoffMs", backoff).put("retry", blockedRetries)
                                    .put("budgetLeftMs", blockedDeadline - SystemClock.uptimeMillis())
                                    .put("direction", outcome.opt("direction")),
                            )
                            Thread.sleep(backoff)
                            continue
                        }
                        progress?.step(
                            "retry-blocked", "failed", attempt = steps + 1, reasonCode = "blocked-budget-exhausted", message = error,
                            detail = JSONObject().put("retries", blockedRetries).put("direction", outcome.opt("direction")),
                        )
                    }
                    progress?.step(
                        "navigate-step", "failed", attempt = steps + 1, reasonCode = focusFailureReasonCode(error), message = error,
                        detail = JSONObject().put("focused", outcome.opt("focused")).put("direction", outcome.opt("direction")),
                    )
                    return finish(navigationFailureJson(error, steps, outcome.opt("focused")))
                }
                "timeout" -> {
                    progress?.step("navigate-step", "failed", attempt = steps + 1, reasonCode = "main-thread-timeout", message = "main thread timeout")
                    return finish(navigationFailureJson("main thread timeout", steps, lastFocused))
                }
            }
            steps++
            if (outcome.optBoolean("viaFocusFinder")) fallbackSteps++
            lastFocused = outcome.optJSONObject("focused")
            progress?.step(
                "navigate-step", "succeeded", attempt = steps,
                detail = JSONObject()
                    .put("direction", outcome.opt("direction"))
                    .put("focused", outcome.opt("focused"))
                    .put("viaFocusFinder", outcome.optBoolean("viaFocusFinder")),
            )
            /*
             * 环检测：焦点在两点间来回跳时，`moved` 每次都是 true，
             * 原实现会一直烧到 maxSteps 才失败，而且报的是「步数用完」——
             * 那是**症状不是原因**，排查的人会以为加大 maxSteps 就能过。
             */
            val here = lastFocused?.optString("runtimeId").orEmpty()
            if (here.isNotEmpty() && !seen.add(here)) {
                progress?.step(
                    "cycle-detected", "failed", attempt = steps, reasonCode = "focus-cycling",
                    detail = JSONObject().put("revisited", here).put("afterSteps", steps),
                )
                return finish(
                    navigationFailureJson(
                        "focus is cycling (revisited " + here + " after " + steps + " steps)", steps, lastFocused,
                    ),
                )
            }
            // 让上一步触发的滚动/动画在**主线程空闲时**跑完，再读下一次焦点。
            Thread.sleep(FOCUS_SETTLE_MS)
        }
        progress?.step("exhausted", "failed", attempt = maxSteps, reasonCode = "max-steps-exhausted", detail = JSONObject().put("maxSteps", maxSteps))
        return finish(navigationFailureJson("maxSteps exhausted", maxSteps, lastFocused))
    }

    /** 一步导航，**只在主线程上跑**：读焦点 → 定方向 → 派发一次方向键。 */
    private fun focusNavigateStep(runtimeId: String, hasPoint: Boolean, x: Float, y: Float): JSONObject {
        val activity = ActivityTracker.currentActivity()
            ?: return JSONObject().put("status", "failed").put("error", "no resumed activity")
        val roots = activeWindowRoots(activity)
        // 焦点、导航根、目标必须取自**同一个窗口**：原来目标在所有窗口里找，
        // 而按键派发与焦点读取只用 roots.first —— 目标落在别的窗口（如弹窗）时，
        // 键发给了错的根，然后一路空转到步数用完。
        val hit = roots.firstNotNullOfOrNull { entry ->
            val found = if (hasPoint) focusableAt(entry.root, x, y) else findViewByRuntimeId(entry.root, runtimeId)
            found?.let { entry.root to it }
        } ?: return JSONObject().put("status", "failed")
            .put(
                "error",
                if (hasPoint) "no focusable target at (" + x + "," + y + ")"
                else "target not attached (offscreen or not laid out): runtimeId=" + runtimeId,
            )
        val (navRoot, targetView) = hit

        val focused = navRoot.findFocus()
        if (focused === targetView) {
            return JSONObject().put("status", "arrived").put("focused", focusedIdentity(targetView))
        }
        if (focused == null) {
            // 无当前焦点：直接给目标焦点（等价 ViewRootImpl 对无焦点窗口的首键行为）
            return if (targetView.requestFocus()) {
                JSONObject().put("status", "arrived").put("focused", focusedIdentity(targetView))
            } else {
                JSONObject().put("status", "failed").put("error", "no current focus and target refused focus")
            }
        }
        val dir = navigationDirection(focused, targetView)
        val outcome = dispatchDirectionKey(navRoot, keycodeForDirection(dir), dir)
        val now = navRoot.findFocus()
        if (!outcome.moved) {
            return JSONObject().put("status", "failed").put("error", "focus did not move (direction blocked)")
                .put("direction", focusDirectionName(dir))
                .put("focused", if (now != null) focusedIdentity(now) else JSONObject.NULL)
        }
        return JSONObject()
            .put("status", "moving")
            .put("direction", focusDirectionName(dir))
            .put("viaFocusFinder", outcome.viaFocusFinder)
            .put("focused", if (now != null) focusedIdentity(now) else JSONObject.NULL)
    }

    /**
     * 坐标处**能拿焦点**的那个 view。
     *
     * 命中的往往是不可聚焦的子节点（帧享那台上就是 `ItemClassic` 里的 `CloudViewClassic`），
     * 焦点属于它的某个祖先，所以要沿父链上行找第一个 `isFocusable` 的。
     * 找不到就返回 null —— 让上层如实说"这儿没有可聚焦目标"，而不是随便挑一个。
     */
    private fun focusableAt(root: View, x: Float, y: Float): View? {
        var view: View? = findTopmostViewAt(root, x, y)
        while (view != null) {
            if (view.isFocusable && view.visibility == View.VISIBLE) return view
            view = view.parent as? View
        }
        return null
    }

    private fun navigationFailureJson(error: String, steps: Int, focused: Any?): JSONObject =
        JSONObject().put("success", false).put("error", error).put("steps", steps)
            .put("focused", focused ?: JSONObject.NULL)

    /**
     * 306 —— focusNavigate 的分步进度（D9 双出口）：每步既经 [broadcastEvent] 实时发 `operationProgress`，
     * 也累进 [array] 随 ack 的 `progress` 回 core。事件壳与 core 侧 `OperationProgressEvent` 同形；
     * `deviceId` 端上不知道（那是 core 的投影 id），留空由 core 在订阅处补齐。
     * 与 gateway 侧 reporter 同一上限（[MAX_PROGRESS_STEPS]，对齐 TS 的 `OPERATION_PROGRESS_MAX_STEPS`）；
     * detail 只放焦点节点 / 方向这类小对象。
     */
    private inner class FocusProgressReporter(private val requestId: String, private val maxSteps: Int) {
        val array = JSONArray()
        private var sequence = 0
        private val startedAt = SystemClock.uptimeMillis()
        /**
         * 时间戳格式化器缓存成字段：焦点导航最多 64 步、每步都要一次，而 `SimpleDateFormat`
         * 的构造开销不小。整个循环跑在同一个线程上，复用一个实例是安全的
         * （`SimpleDateFormat` 非线程安全，别把它提到 companion object 去共享）。
         */
        private val isoFormat = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", java.util.Locale.US)
            .apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }

        fun step(
            phase: String,
            status: String,
            attempt: Int? = null,
            reasonCode: String? = null,
            message: String? = null,
            detail: JSONObject? = null,
        ) {
            if (array.length() >= MAX_PROGRESS_STEPS) return
            sequence += 1
            val event = JSONObject()
                .put("requestId", requestId)
                .put("deviceId", "")
                .put("operation", "focusNavigate")
                .put("sequence", sequence)
                .put("elapsedMs", SystemClock.uptimeMillis() - startedAt)
                .put("at", isoUtcNow())
                .put("phase", phase)
                .put("status", status)
                .put("backend", "sdk")
                .put("totalAttempts", maxSteps)
            if (attempt != null) event.put("attempt", attempt)
            if (reasonCode != null) event.put("reasonCode", reasonCode)
            if (message != null) event.put("message", message)
            if (detail != null) event.put("detail", detail)
            array.put(event)
            broadcastEvent("operationProgress", event)
        }

        private fun isoUtcNow(): String {
            return isoFormat.format(java.util.Date())
        }
    }

    /** 进度 detail 里的方向名，与 CLI 渲染约定一致（up / down / left / right）。 */
    private fun focusDirectionName(direction: Int): String = when (direction) {
        View.FOCUS_UP -> "up"
        View.FOCUS_DOWN -> "down"
        View.FOCUS_LEFT -> "left"
        View.FOCUS_RIGHT -> "right"
        else -> "unknown"
    }

    /** 端上既有的 error 文案 → 进度事件的 reasonCode（文案本身仍原样放在 message 里）。 */
    private fun focusFailureReasonCode(error: String): String = when {
        error.startsWith("time budget exhausted") -> "time-budget-exhausted"
        error.startsWith("focus did not move") -> "direction-blocked"
        error.startsWith("no focusable target") -> "no-focusable-target"
        error.startsWith("target not attached") -> "target-not-attached"
        error.startsWith("no current focus") -> "target-refused-focus"
        error.startsWith("no resumed activity") -> "no-resumed-activity"
        else -> "navigate-failed"
    }

    private fun navigationFailure(error: String, steps: Int, focused: View?): JSONObject {
        val o = JSONObject().put("success", false).put("error", error).put("steps", steps)
        o.put("focused", if (focused != null) focusedIdentity(focused) else JSONObject.NULL)
        return o
    }

    private fun focusedIdentity(view: View): JSONObject = JSONObject()
        .put("runtimeId", runtimeId(view))
        .put("className", view.javaClass.name)
        .put("accessibilityId", resourceEntryName(view))
        // 导航是按 `contentDescription`（接入方的 zr:* 锚点）找的，回执却只报
        // resourceEntryName —— 调用方拿回执确认不了「到的是不是我要的那个」。
        .put("contentDescription", view.contentDescription?.toString() ?: JSONObject.NULL)

    /** TV 页面为横向 band 堆叠：垂直优先进入目标纵向带，再横向收尾。阈值见 `NAV_VERTICAL_BAND_DP`。 */
    private fun navigationDirection(focused: View, target: View): Int {
        val from = IntArray(2); focused.getLocationOnScreen(from)
        val to = IntArray(2); target.getLocationOnScreen(to)
        val density = focused.resources.displayMetrics.density
        val dx = (to[0] + target.width / 2f) - (from[0] + focused.width / 2f)
        val dy = (to[1] + target.height / 2f) - (from[1] + focused.height / 2f)
        return when {
            Math.abs(dy) > NAV_VERTICAL_BAND_DP * density -> if (dy > 0) View.FOCUS_DOWN else View.FOCUS_UP
            Math.abs(dx) > 8 * density -> if (dx > 0) View.FOCUS_RIGHT else View.FOCUS_LEFT
            Math.abs(dy) > Math.abs(dx) -> if (dy > 0) View.FOCUS_DOWN else View.FOCUS_UP
            else -> if (dx > 0) View.FOCUS_RIGHT else View.FOCUS_LEFT
        }
    }

    private fun keycodeForDirection(direction: Int): Int = when (direction) {
        View.FOCUS_UP -> KeyEvent.KEYCODE_DPAD_UP
        View.FOCUS_DOWN -> KeyEvent.KEYCODE_DPAD_DOWN
        View.FOCUS_LEFT -> KeyEvent.KEYCODE_DPAD_LEFT
        else -> KeyEvent.KEYCODE_DPAD_RIGHT
    }

    /**
     * 返回**这一发事件有没有被消费**（planning/301 Phase 1）。
     *
     * 以前这里把 `dispatchTouchEvent` 的返回值直接丢掉，于是"派发进了一个没人接的树"
     * 与"真的点到了"在回执上完全同形 —— 233 §2.1 那类假成功的一半就出在这。
     * 注意消费与否只说明事件有没有被某个 View 接走，**不代表业务动作真的发生了**
     * （TV 上尤其：`OnClickListener` 存在但内部依赖焦点态时，消费为 true 而页面不动）。
     * 所以它是"能证伪不能证实"的信号：false 一定没做成，true 只是没被证伪。
     */
    private fun dispatchTouch(root: View, action: Int, downTime: Long, eventTime: Long, x: Float, y: Float): Boolean {
        val event = MotionEvent.obtain(downTime, eventTime, action, x, y, 0)
        return try {
            root.dispatchTouchEvent(event)
        } finally {
            event.recycle()
        }
    }

    private fun rootLocalPoint(root: View, screenX: Float, screenY: Float): Pair<Float, Float> {
        val location = IntArray(2)
        root.getLocationOnScreen(location)
        val density = hostDensity()
        return Pair(screenX * density - location[0], screenY * density - location[1])
    }

    private fun selectOid(params: JSONObject?): Int? {
        if (params == null) return null
        val oid = params.opt("oid")
        when (oid) {
            is Number -> return oid.toInt()
            is String -> oid.toIntOrNull()?.let { return it }
        }
        val runtimeId = params.optString("runtimeId", "")
        Regex("^@(?:ios|android)(?:-[a-z]+)?-(\\d+)$").find(runtimeId)?.groupValues?.getOrNull(1)?.toIntOrNull()?.let {
            return it
        }
        val nodeId = params.optString("nodeId", "")
        nodeId.toIntOrNull()?.let { return it }
        return Regex("^@(?:ios|android)(?:-[a-z]+)?-(\\d+)$").find(nodeId)?.groupValues?.getOrNull(1)?.toIntOrNull()
    }

    private fun resolveSource(params: JSONObject?): String? {
        params ?: return null
        val source = params.optString("source", "")
        if (source.isNotEmpty()) return source
        val runtimeId = params.optString("runtimeId", "")
        return Regex("^@(?:ios|android)-([a-z]+)-\\d+$").find(runtimeId)?.groupValues?.getOrNull(1)
    }

    private fun selectDurationMs(params: JSONObject?): Long =
        params?.optLong("durationMs", 1200L)?.coerceIn(50L, 5_000L) ?: 1200L

    private fun screenshotOids(params: JSONObject?): List<Int> {
        if (params == null) return emptyList()
        val array = params.optJSONArray("oids")
        if (array != null) {
            return (0 until array.length()).mapNotNull { index ->
                when (val value = array.opt(index)) {
                    is Number -> value.toInt()
                    is String -> value.toIntOrNull() ?: Regex("^@(?:ios|android)-(\\d+)$").find(value)?.groupValues?.getOrNull(1)?.toIntOrNull()
                    else -> null
                }
            }
        }
        return selectOid(params)?.let { listOf(it) } ?: emptyList()
    }

    private fun screenshotTasks(params: JSONObject?): List<String> {
        val array = params?.optJSONArray("tasks") ?: return listOf("group")
        val tasks = (0 until array.length()).mapNotNull { index ->
            array.optString(index).takeIf { it == "solo" || it == "group" }
        }
        return tasks.ifEmpty { listOf("group") }
    }

    private fun findViewByOid(view: View, oid: Int): View? {
        if (System.identityHashCode(view) == oid) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                val found = findViewByOid(view.getChildAt(index), oid)
                if (found != null) return found
            }
        }
        return null
    }

    private fun findViewByOid(roots: List<WindowRootSnapshot>, oid: Int): View? {
        for (window in roots.sortedByDescending { it.level }) {
            val found = findViewByOid(window.root, oid)
            if (found != null) return found
        }
        return null
    }

    private fun rootContainingView(roots: List<WindowRootSnapshot>, view: View): View? {
        return roots.firstOrNull { it.root === view || isDescendantOf(view, it.root) }?.root
    }

    private data class RenderedViewScreenshot(
        val base64: String,
        val width: Int,
        val height: Int,
    )

    private fun renderViewScreenshot(view: View, task: String): RenderedViewScreenshot? {
        if (view.width <= 0 || view.height <= 0) return null
        val hiddenChildren = ArrayList<View>()
        if (task == "solo" && view is ViewGroup) {
            for (index in 0 until view.childCount) {
                val child = view.getChildAt(index)
                if (child.visibility == View.VISIBLE) {
                    hiddenChildren.add(child)
                    child.visibility = View.INVISIBLE
                }
            }
        }
        return try {
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(Canvas(bitmap))
            val bytes = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, bytes)
            bitmap.recycle()
            RenderedViewScreenshot(
                base64 = AndroidBase64.encodeToString(bytes.toByteArray(), AndroidBase64.NO_WRAP),
                width = view.width,
                height = view.height,
            )
        } finally {
            hiddenChildren.forEach { it.visibility = View.VISIBLE }
        }
    }

    private fun highlightView(root: View, target: View, durationMs: Long) {
        val rootGroup = root as? ViewGroup ?: return
        val oid = System.identityHashCode(target)
        clearSelectHighlights(oid)

        val rootLocation = IntArray(2)
        val targetLocation = IntArray(2)
        root.getLocationOnScreen(rootLocation)
        target.getLocationOnScreen(targetLocation)
        val rect = RectF(
            (targetLocation[0] - rootLocation[0] - 2).toFloat(),
            (targetLocation[1] - rootLocation[1] - 2).toFloat(),
            (targetLocation[0] - rootLocation[0] + target.width + 2).toFloat(),
            (targetLocation[1] - rootLocation[1] + target.height + 2).toFloat(),
        )
        val overlay = SelectHighlightView(root.context, rect).apply {
            isClickable = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        rootGroup.addView(
            overlay,
            ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        selectHighlightOverlays[oid] = overlay
        overlay.postDelayed({
            if (selectHighlightOverlays[oid] === overlay) {
                rootGroup.removeView(overlay)
                selectHighlightOverlays.remove(oid)
            }
        }, durationMs)
    }

    private fun clearSelectHighlights(oid: Int? = null) {
        if (oid != null) {
            selectHighlightOverlays.remove(oid)?.let { overlay ->
                (overlay.parent as? ViewGroup)?.removeView(overlay)
            }
            return
        }
        selectHighlightOverlays.values.forEach { overlay ->
            (overlay.parent as? ViewGroup)?.removeView(overlay)
        }
        selectHighlightOverlays.clear()
    }

    /**
     * 人手直接摸屏幕时在**设备端**画触点（planning/32 `sources.device`）。
     *
     * 画不画由 `touchVisualizerCanDraw("device")` 决定，它已经卡了
     * `mode == "sdk-overlay"` + `sources.device.show` —— 与 agent 触点同一套判据。
     * 非 `sdk-overlay` 时这里直接不画，改由 server 把事件推给 Web 画（两边同时画是重影）。
     *
     * 必须在主线程调：下面动的是 View 树。调用方（InteractionMonitor 的
     * dispatchTouchEvent）本来就在主线程，所以不再多一次 post。
     */
    /** 返回是否真的画了 —— server 靠它决定要不要再推给 Web（见 protocol 的 DeviceTouchEvent.drawn）。 */
    internal fun drawDeviceTouch(command: JSONObject): Boolean {
        if (!touchVisualizerCanDraw("device")) return false
        // 拿不到前台 Activity 就画不出来（App 刚切后台等）——这正是必须如实上报、
        // 而不能按 mode 推断的那类情况：mode 说"画在设备端"，实际一笔都没画。
        val root = ActivityTracker.currentActivity()?.window?.decorView ?: return false
        showTouchVisualizer(root, command, "device")
        return true
    }

    private fun showTouchVisualizer(root: View, command: JSONObject, source: String = "agent") {
        if (!touchVisualizerCanDraw(source)) return
        val rootGroup = root as? ViewGroup ?: return

        // 连续触点单独走一条：拖动是一笔手势，不是一串独立的点击。每个 touchMoved 各画
        // 一个圆的话，rAF 节奏推流下屏幕上会同时叠着几十个（与 iOS 侧同一问题）。
        when (command.optString("kind")) {
            "touchBegan" -> {
                // 先不画：这一下可能是点击也可能是拖动的开头，等位移过了 slop 才知道。
                // 人手的单击因此不再留下轨迹起点，改由 touchEnded 画水波 —— 与 agent tap 一致。
                val touchId = command.optString("touchId", "")
                val point = touchVisualizerPoint(root, command)
                if (touchId.isNotEmpty() && point != null) {
                    pendingTouchTaps[touchId] = PendingTouchTap(point.first, point.second, source)
                }
                return
            }
            "touchMoved" -> {
                updateStreamingTouchTrail(rootGroup, root, command, source)
                return
            }
            "touchEnded" -> {
                endStreamingTouchTrail(root, command, source)
                return
            }
            "swipe" -> {
                showDiscreteSwipeTrail(rootGroup, root, command, source)
                return
            }
        }

        val point = touchVisualizerPoint(root, command) ?: return
        showTouchTapMarker(rootGroup, root, point.first, point.second, source)
    }

    /**
     * 设备端点击标记 —— **一个头点**，不是水波。
     *
     * agent 的 tap/doubleTap/longPress 与人手的单击（touchBegan→touchEnded 位移不过 slop）
     * 都走这里，所以设备端所有触点都是同一个视觉语言：点击 = 头点，拖动 = 轨迹 + 同款头点。
     * 水波只在 Web 画（浏览器里那份是即时跟手的，扩散动画在那儿才读得出「点了一下」）。
     */
    private fun showTouchTapMarker(rootGroup: ViewGroup, root: View, x: Float, y: Float, source: String) {
        val color = touchVisualizerColor(source)
        val opacity = touchVisualizerOpacity()
        val overlay = TouchIndicatorView(root.context, x, y, color, opacity).apply {
            isClickable = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        rootGroup.addView(
            overlay,
            ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        overlay.postDelayed({
            (overlay.parent as? ViewGroup)?.removeView(overlay)
        }, 900L)
    }

    /** 已 began 但还没超过 slop 的手势：起点先记着，不画。 */
    private data class PendingTouchTap(val x: Float, val y: Float, val source: String)

    private val pendingTouchTaps = mutableMapOf<String, PendingTouchTap>()

    /**
     * 单击判据：整笔位移不超过这个距离就当点击，画成与 agent tap 一致的水波。
     *
     * 取 ViewConfiguration 的 scaledTouchSlop —— 系统认定「这还算点击不算滑动」的同一把尺，
     * 比自己拍一个像素值稳，也天然跟随屏幕密度。
     */
    private fun touchTapSlopPx(root: View): Double =
        android.view.ViewConfiguration.get(root.context).scaledTouchSlop.toDouble()

    /**
     * 能不能画：总开关 + 渲染路径 + **这条输入的来源是否要显示**。
     *
     * 最后一项此前一直没实现——`sources` 配置早就在（默认 `user.show = false`），但
     * 判据只看 `enabled && mode`，于是用户在 Web 上拖动时设备也画一份，与 Web 自己那份
     * 重复。取不到对应 source 配置时**按显示处理**：漏配只多画一个点，反过来会让 agent
     * 的操作静默不可见——那正是 TouchVisualizer 立项要解决的问题本身。
     */
    private fun touchVisualizerCanDraw(source: String = "agent"): Boolean {
        if (!touchVisualizerUsesDeviceOverlay(touchVisualizerConfig)) return false
        val entry = touchVisualizerConfig.optJSONObject("sources")?.optJSONObject(source) ?: return true
        return entry.optBoolean("show", true)
    }

    /**
     * 进行中的拖动轨迹（按 touchId）。
     *
     * 每笔都带自愈超时：`touchEnded` 不保证会到（连接掉线、页面刷新、app 切后台都会
     * 让这一笔断在半路），而一条不会消失的轨迹会一直印在屏幕、LiveView 帧和录屏里。
     * 与 iOS 侧的 `streamingTouchCursorTimeout` 同一思路。
     */
    private val streamingTouchTrails = StreamingTouchTrailRegistry<TouchTrailView>(
        postDelayed = { trail, runnable, delayMs -> trail.postDelayed(runnable, delayMs) },
        removeCallback = { trail, runnable -> trail.removeCallbacks(runnable) },
        onExpired = ::fadeOutTrail,
    )

    private fun updateStreamingTouchTrail(rootGroup: ViewGroup, root: View, command: JSONObject, source: String = "agent") {
        val touchId = command.optString("touchId", "")
        if (touchId.isEmpty()) return
        val point = touchVisualizerPoint(root, command) ?: return

        // 还在「可能是点击」阶段：位移没过 slop 就先不画；一超阈值才转成轨迹，
        // 且起点补在 touchBegan 那个位置上，方向信息不丢。
        val pending = pendingTouchTaps[touchId]
        if (pending != null) {
            val dx = point.first - pending.x
            val dy = point.second - pending.y
            if (kotlin.math.hypot(dx.toDouble(), dy.toDouble()) <= touchTapSlopPx(root)) return
            pendingTouchTaps.remove(touchId)
            startStreamingTouchTrail(rootGroup, root, touchId, pending.x, pending.y, pending.source)
        }

        val existing = streamingTouchTrails[touchId]
        if (existing != null && existing.parent != null) {
            existing.addPoint(point.first, point.second)
            armTrailWatchdog(touchId, existing)
            return
        }

        startStreamingTouchTrail(rootGroup, root, touchId, point.first, point.second, source)
    }

    /**
     * 起一条新轨迹。抽出来是因为有两个入口：常规的首个 move，以及「pending 点击超过 slop
     * 后转成拖动」那条 —— 后者要把起点补在 touchBegan 的位置，否则方向读不出来。
     */
    private fun startStreamingTouchTrail(
        rootGroup: ViewGroup,
        root: View,
        touchId: String,
        x: Float,
        y: Float,
        source: String,
    ) {
        val trail = TouchTrailView(
            root.context,
            x,
            y,
            touchVisualizerColor(source),
            touchVisualizerOpacity(),
        ).apply {
            isClickable = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        rootGroup.addView(
            trail,
            ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        streamingTouchTrails.register(touchId, trail)
        armTrailWatchdog(touchId, trail)
    }

    private fun endStreamingTouchTrail(root: View, command: JSONObject, source: String = "agent") {
        val touchId = command.optString("touchId", "")
        // 全程没超过 slop = 这是一次点击，画水波而不是轨迹（与 agent tap 同一个画法）。
        val pending = pendingTouchTaps.remove(touchId)
        if (pending != null) {
            val point = touchVisualizerPoint(root, command) ?: Pair(pending.x, pending.y)
            (root as? ViewGroup)?.let { showTouchTapMarker(it, root, point.first, point.second, pending.source) }
            return
        }
        val trail = streamingTouchTrails.take(touchId) ?: return
        touchVisualizerPoint(root, command)?.let { trail.addPoint(it.first, it.second) }
        fadeOutTrail(trail)
    }

    /** 离散 swipe：起点 → 终点一次性画完。原先只在起点画一个圆，看不出滑去了哪。 */
    private fun showDiscreteSwipeTrail(rootGroup: ViewGroup, root: View, command: JSONObject, source: String = "agent") {
        val from = rootLocalPoint(root, command.optFloat("fromX"), command.optFloat("fromY"))
        val to = rootLocalPoint(root, command.optFloat("toX"), command.optFloat("toY"))
        if (!command.has("fromX") || !command.has("toX")) return
        val trail = TouchTrailView(
            root.context,
            from.first,
            from.second,
            touchVisualizerColor(source),
            touchVisualizerOpacity(),
        ).apply {
            isClickable = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        rootGroup.addView(
            trail,
            ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        trail.addPoint(to.first, to.second)
        fadeOutTrail(trail)
    }

    private fun armTrailWatchdog(touchId: String, trail: TouchTrailView) {
        streamingTouchTrails.arm(touchId, trail, TRAIL_WATCHDOG_MS)
    }

    private fun clearStreamingTouchTrails() {
        // pending 里只有起点、没有 view，清掉即可 —— 但必须清：否则配置关掉之后，
        // 那笔手势的 touchEnded 还会补画一个水波出来。
        pendingTouchTaps.clear()
        streamingTouchTrails.clear().forEach { trail ->
            trail.animate().cancel()
            (trail.parent as? ViewGroup)?.removeView(trail)
        }
    }

    /** 抬手后停留 → 淡出 → 移除，与 iOS 的 250 + 250 一致。 */
    private fun fadeOutTrail(trail: TouchTrailView) {
        trail.postDelayed({
            trail.animate().alpha(0f).setDuration(TRAIL_FADE_MS).withEndAction {
                (trail.parent as? ViewGroup)?.removeView(trail)
            }.start()
        }, TRAIL_HOLD_MS)
    }

    private fun touchVisualizerPoint(root: View, command: JSONObject): Pair<Float, Float>? {
        val x = when {
            command.has("x") -> command.optFloat("x")
            command.has("fromX") -> command.optFloat("fromX")
            else -> return null
        }
        val y = when {
            command.has("y") -> command.optFloat("y")
            command.has("fromY") -> command.optFloat("fromY")
            else -> return null
        }
        return rootLocalPoint(root, x, y)
    }

    private fun touchVisualizerOpacity(): Float =
        touchVisualizerConfig
            .optJSONObject("appearance")
            ?.optDouble("opacity", 0.7)
            ?.toFloat()
            ?.coerceIn(0.05f, 1f)
            ?: 0.7f

    /**
     * 按来源取色：agent / user / device 各一色，远端观众要能一眼分出「谁在操作」。
     *
     * 此前写死读 `sources.agent.color`，无视传入来源 —— 人手直接摸真机画出来的也是
     * agent 蓝，与 agent 自己的操作混作一团。iOS 侧同一个问题，一起修的。
     */
    private fun touchVisualizerColor(source: String = "agent"): Int {
        val sources = touchVisualizerConfig.optJSONObject("sources")
        val hex = sources?.optJSONObject(source)?.optString("color").takeUnless { it.isNullOrBlank() }
            ?: sources?.optJSONObject("agent")?.optString("color").takeUnless { it.isNullOrBlank() }
            ?: "#3B82F6"
        return parseHexColor(hex) ?: Color.rgb(59, 130, 246)
    }

    private fun parseHexColor(value: String): Int? {
        val trimmed = value.trim().removePrefix("#")
        if (trimmed.length != 6) return null
        return trimmed.toLongOrNull(16)?.let { rgb ->
            Color.rgb(((rgb shr 16) and 0xff).toInt(), ((rgb shr 8) and 0xff).toInt(), (rgb and 0xff).toInt())
        }
    }

    private fun findRootView(): View? =
        ActivityTracker.currentActivity()?.window?.decorView

    private fun showTimestampOverlay(precision: String) {
        timestampHandler.post {
            val root = findRootView() ?: return@post
            val rootGroup = root as? ViewGroup ?: return@post
            val view = TimestampOverlayView(root.context, precision)
            view.isClickable = false
            view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            rootGroup.addView(
                view,
                ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT),
            )
            timestampOverlayView = view
            view.startUpdating(timestampHandler)
        }
    }

    private fun removeTimestampOverlay() {
        timestampHandler.post {
            timestampOverlayView?.let { view ->
                view.stopUpdating()
                (view.parent as? ViewGroup)?.removeView(view)
            }
            timestampOverlayView = null
        }
    }

    private fun runtimeId(view: View): String =
        "@android-${System.identityHashCode(view)}"

    private fun logicalFrameJson(view: View): JSONObject {
        val location = IntArray(2)
        view.getLocationOnScreen(location)
        val density = hostDensity()
        return JSONObject()
            .put("x", round2(location[0].toFloat() / density))
            .put("y", round2(location[1].toFloat() / density))
            .put("width", round2(view.width.toFloat() / density))
            .put("height", round2(view.height.toFloat() / density))
    }

    private fun org.json.JSONObject.optFloat(name: String): Float =
        if (has(name)) optDouble(name).toFloat() else 0f

    private fun jsonObjectToMap(json: JSONObject?): Map<String, Any?> {
        if (json == null) return emptyMap()
        return json.keys().asSequence().associateWith { key ->
            val value = json.opt(key)
            if (value == JSONObject.NULL) null else value
        }
    }

    private fun <T> runOnMain(defaultValue: T, timeoutMs: Long = 2_000L, block: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return block()
        }
        val result = AtomicReference(defaultValue)
        val latch = CountDownLatch(1)
        Handler(Looper.getMainLooper()).post {
            try {
                result.set(block())
            } finally {
                latch.countDown()
            }
        }
        latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        return result.get()
    }
}

private class AnnotationHighlightView(
    context: Context,
    private val rect: RectF,
    color: Int,
) : View(context) {
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = Color.argb(42, Color.red(color), Color.green(color), Color.blue(color))
        style = Paint.Style.FILL
    }
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        style = Paint.Style.STROKE
        strokeWidth = 4f
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        canvas.drawRect(rect, fillPaint)
        canvas.drawRect(rect, strokePaint)
    }
}

private class SelectHighlightView(
    context: Context,
    private val rect: RectF,
) : View(context) {
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(42, 255, 214, 10)
        style = Paint.Style.FILL
    }
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(255, 59, 48)
        style = Paint.Style.STROKE
        strokeWidth = 4f
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        canvas.drawRect(rect, fillPaint)
        canvas.drawRect(rect, strokePaint)
    }
}

/** 与 iOS `TouchMarkerStyle` 对齐（dp ≈ iOS pt），随屏幕密度换算成 px。 */
/**
 * 焦点导航进度的条数上限，与 TS 侧 `OPERATION_PROGRESS_MAX_STEPS` 同值；两边要一起调。
 * （放文件级而不是 `FocusProgressReporter` 里：Kotlin 的 inner class 不能有 companion object。）
 */
private const val MAX_PROGRESS_STEPS = 256

private const val TRAIL_ORIGIN_DP = 20f
private const val TRAIL_HEAD_DP = 26f
private const val TRAIL_LINE_DP = 5f
private const val TRAIL_MIN_STEP_DP = 2f
private const val TRAIL_HOLD_MS = 250L
private const val TRAIL_FADE_MS = 250L
/** 没有后续点就自己收尾；rAF 推流的间隔是毫秒级，正常拖动永远够不着。 */
private const val TRAIL_WATCHDOG_MS = 3000L

/**
 * 一笔拖动的可视化：起点空心圈 + 轨迹折线 + 头点实心圆。
 *
 * 形状照 planning/32 的显示语义，目标取自 32a：**「让用户看清滑动的方向和距离，
 * 而不是跟踪手指轨迹」**。这句话同时否掉了两种做法——每个 touchMoved 画一个圆
 * （糊成一片），以及只画一个跟手的点（任一静止帧里读不出从哪滑到哪）。
 */
private class TouchTrailView(
    context: Context,
    startX: Float,
    startY: Float,
    color: Int,
    opacity: Float,
) : View(context) {
    private val density = context.resources.displayMetrics.density
    private val points = mutableListOf(startX to startY)
    private val path = Path()
    private val minStepPx = TRAIL_MIN_STEP_DP * density

    private val linePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = Color.argb(
            (opacity * 255).roundToInt().coerceIn(1, 255),
            Color.red(color), Color.green(color), Color.blue(color),
        )
        style = Paint.Style.STROKE
        strokeWidth = TRAIL_LINE_DP * density
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = linePaint.color
        style = Paint.Style.FILL
    }
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = Color.argb(
            ((opacity + 0.2f).coerceAtMost(1f) * 255).roundToInt(),
            Color.red(color), Color.green(color), Color.blue(color),
        )
        style = Paint.Style.STROKE
        strokeWidth = 3f * density
    }

    /** 最小位移采样：相邻点常常只差零点几 px，全存只是让 path 变长，读起来没差别。 */
    fun addPoint(x: Float, y: Float) {
        val last = points.last()
        if (hypot(x - last.first, y - last.second) < minStepPx) return
        points.add(x to y)
        rebuildPath()
        invalidate()
    }

    private fun rebuildPath() {
        path.reset()
        points.forEachIndexed { index, (px, py) ->
            if (index == 0) path.moveTo(px, py) else path.lineTo(px, py)
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (points.size >= 2) canvas.drawPath(path, linePaint)
        val (ox, oy) = points.first()
        val (hx, hy) = points.last()
        // 起点空心、做小：一眼可辨「从哪儿开始」，又不跟头点抢注意力——
        // 两者同样醒目的话，静止帧里读不出方向。
        canvas.drawCircle(ox, oy, TRAIL_ORIGIN_DP * density / 2f, strokePaint)
        canvas.drawCircle(hx, hy, TRAIL_HEAD_DP * density / 2f, fillPaint)
        canvas.drawCircle(hx, hy, TRAIL_HEAD_DP * density / 2f, strokePaint)
    }
}

private class TouchIndicatorView(
    context: Context,
    private val x: Float,
    private val y: Float,
    color: Int,
    opacity: Float,
) : View(context) {
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = Color.argb((opacity * 255).roundToInt().coerceIn(1, 255), Color.red(color), Color.green(color), Color.blue(color))
        style = Paint.Style.FILL
    }
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = Color.argb(((opacity + 0.2f).coerceAtMost(1f) * 255).roundToInt(), Color.red(color), Color.green(color), Color.blue(color))
        style = Paint.Style.STROKE
        strokeWidth = 4f
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        // 与轨迹头点**同一个尺寸**（TRAIL_HEAD_DP）：设备端所有触点都长成头点，
        // 水波只留在 Web（planning/todo 2026-08-15 的决定）。
        // 原先是写死的 34px —— 既不随屏幕密度，也和头点对不上，于是同一次点击在
        // 「人手 vs agent」「设备端 vs Web」之间有三种不同的样子。
        val r = TRAIL_HEAD_DP * resources.displayMetrics.density / 2f
        canvas.drawCircle(x, y, r, fillPaint)
        canvas.drawCircle(x, y, r, strokePaint)
    }
}

private class TimestampOverlayView(
    context: Context,
    private val precision: String,
) : View(context) {
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        textSize = 24f
        typeface = android.graphics.Typeface.MONOSPACE
        textAlign = Paint.Align.CENTER
    }
    private val bgPaint = Paint().apply {
        color = Color.argb(140, 0, 0, 0)
        style = Paint.Style.FILL
    }
    private val formatter = java.text.SimpleDateFormat(
        if (precision == "sec") "HH:mm:ss" else "HH:mm:ss.SSS",
        java.util.Locale.US,
    )
    private var running = false
    private var updateRunnable: Runnable? = null

    fun startUpdating(handler: android.os.Handler) {
        running = true
        val interval = if (precision == "sec") 1000L else 50L
        val runnable = object : Runnable {
            override fun run() {
                if (!running) return
                invalidate()
                handler.postDelayed(this, interval)
            }
        }
        updateRunnable = runnable
        handler.post(runnable)
    }

    fun stopUpdating() {
        running = false
        updateRunnable = null
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val text = formatter.format(java.util.Date())
        val textWidth = textPaint.measureText(text)
        val x = width / 2f
        val y = 28f
        val pad = 6f
        canvas.drawRect(x - textWidth / 2 - pad, 2f, x + textWidth / 2 + pad, y + pad, bgPaint)
        canvas.drawText(text, x, y, textPaint)
    }
}


private fun JSONObject.optIntOrNull(key: String): Int? =
    if (has(key)) optInt(key) else null
