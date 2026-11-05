package com.facet.sdk

import android.app.Activity
import android.app.Application
import android.content.Context
import android.os.Bundle
import android.util.Log
import android.view.ViewTreeObserver
import android.view.WindowManager
import androidx.annotation.Keep
import org.json.JSONObject
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

// The SDK entry point. Hosts call init/start directly, but app-side adapters also reach
// members such as handleRemoteUri through Class.forName + getMethod, so nothing here may
// be renamed by the host's R8.
@Keep
object Facet {
    /** Optional App-owned extension; SDK has no knowledge of business classes. */
    @JvmStatic
    @Volatile
    var appStateProvider: ((Context) -> JSONObject?)? = null

    @JvmStatic
    fun registerVirtualCollector(collector: com.facet.sdk.virtualview.VirtualViewCollector) {
        CollectorRegistry.registerAll(listOf(VirtualViewTreeCollector(collector)))
    }

    private val server = AtomicReference<WebSocketServer?>()
    private var installedBuiltinPlugins: Set<FacetBuiltinPlugin>? = null
    private var activeConfiguration: FacetConfiguration? = null
    private val localConfigurationState = LocalConfigurationState()

    /**
     * 是否采集「谁持有这个视图」的字段溯源（planning/65）。默认开，只扫 App 自己的类：
     * release 包实测 115 节点 1 ms、每次快照 +3.3 KB（65 §4.2.1）。每次 full capture 生效，minimal 不采。
     */
    @JvmStatic
    @Volatile
    var ivarTraceEnabled: Boolean = true

    /** 实际生效的采集范围。产品只有两态，ALL_CLASSES 是量成本上界用的内部口径，宿主 API 到不了。 */
    internal val ivarTraceScope: IvarTraceScope
        get() = if (ivarTraceEnabled) IvarTraceScope.APP_CLASSES else IvarTraceScope.OFF

    /**
     * 不传 [configuration] 时**沿用已记录的配置**，而不是回到全新默认值。
     *
     * `FacetInitProvider.onCreate()` 走的就是这条无参路径，而 Android 的时序是
     * `attachBaseContext` → `ContentProvider.onCreate` → `Application.onCreate`。宿主为了尽早
     * 初始化而在 `attachBaseContext` 里调 `init(ctx, config)` 是很常见的写法，若这里取全新默认，
     * 紧随其后的 provider 就会把宿主刚传的 `applicationDeviceId` 清成 null。
     *
     * 语义上：不传参数意味着「我没有意见」，不该被当成「我要求用默认值」。
     */
    @JvmStatic
    @JvmOverloads
    @Synchronized
    fun init(context: Context, configuration: FacetConfiguration = localConfigurationState.current()) {
        // `Application.attachBaseContext` 阶段 `getApplicationContext()` 还是 **null**
        // （`LoadedApk.makeApplication` 尚未把 mApplication 赋上）。而上面的注释与 demo
        // 都把「在 attachBaseContext 里调 init」当成受支持的写法——不兜住这个 null，
        // Kotlin 给平台类型插的非空检查会在下一行直接 NPE，宿主表现为 App 起不来
        // （实测 TAS-AN00：`Unable to instantiate application … NullPointerException`）。
        val selected = configuration.builtInPlugins.toSet() + FacetBuiltinPlugin.IDENTITY
        check(installedBuiltinPlugins == null || installedBuiltinPlugins == selected) {
            "Changing native plugins requires an App restart"
        }
        installedBuiltinPlugins = selected
        val appContext = context.applicationContext ?: context
        if (selected.contains(FacetBuiltinPlugin.CAPTURE)) com.facet.sdk.paint.AndroidPaintInspector.initialize(appContext)
        localConfigurationState.record(configuration.copy(builtInPlugins = selected))
        ActivityTracker.install(appContext)
        if (selected.contains(FacetBuiltinPlugin.WEBVIEW)) com.facet.sdk.webview.WebViewSupport.installDefault()
        if (selected.contains(FacetBuiltinPlugin.FRAMEWORKS)) VirtualViewCollectorInstaller.installDefault(appContext)
        if (server.get() != null && activeConfiguration == configuration) {
            Log.i("FacetSDK", "init skipped; already running portRange=${configuration.portStart}-${configuration.portEnd}")
            return
        }

        Log.i("FacetSDK", "init portRange=${configuration.portStart}-${configuration.portEnd}")
        val next = WebSocketServer(appContext, configuration.copy(builtInPlugins = selected))
        val monitor = if (selected.contains(FacetBuiltinPlugin.EVENTS)) InteractionMonitor(
            onInteraction = { payload -> next.broadcastEvent("userInteraction", payload) },
            // 用 DevicePluginRuntime 的统一 fan-out，**不要**直接 next.broadcastEvent：
            // 后者只发给「连进来」的客户端（gateway 经 adb forward 那条）。而 Android 的
            // app plane 是 SDK **连出去**的 relay（app → core 的 /sdk-relay），core 侧
            // 订阅的正是那一条。只发 server 那路的话，SDK 日志显示 outputs=2、帧也写了，
            // core 却一条都收不到 —— 实测就卡在这里很久。
            onDeviceTouch = { payload ->
                // 设备端自己画（sdk-overlay 时）——判据在 drawDeviceTouch 里，与 agent 同一套。
                val drawn = next.drawDeviceTouch(
                    JSONObject()
                        .put("kind", when (payload.optString("phase")) {
                            "began" -> "touchBegan"
                            "moved" -> "touchMoved"
                            else -> "touchEnded"   // ended / cancelled 都按抬手收尾
                        })
                        .put("touchId", payload.optString("touchId"))
                        .put("x", payload.optDouble("x"))
                        .put("y", payload.optDouble("y"))
                )
                // 如实上报画没画：server 据此决定要不要再推给 Web，画不了时不会静默丢掉。
                DevicePluginRuntime.broadcastTransportEvent("deviceTouch", payload.put("drawn", drawn))
            },
        ) else null
        next.interactionMonitor = monitor
        server.getAndSet(next)?.stop()
        activeConfiguration = configuration
        next.start()
        ActivityTracker.onBackground = { server.get()?.suspendForBackground() }
        ActivityTracker.onForeground = { server.get()?.resumeFromBackground() }
        ActivityTracker.onActivityResumedCallback = { activity ->
            server.get()?.interactionMonitor?.start(activity)
            // 188 §4.4 L1 —— 失焦信号。串在既有回调里，不另抢一份。
            if (selected.contains(FacetBuiltinPlugin.DEBUG)) AlertSignalEmitter.onActivityResumed(activity)
            // planning/335 P3 —— 界面树变化信号，让服务端 wait 由定时抓帧改为变化唤醒。
            if (selected.contains(FacetBuiltinPlugin.EVENTS)) ViewTreeChangeEmitter.onActivityResumed(activity)
        }
        EventStore.record(
            "facet.sdk.started",
            mapOf(
                "portStart" to configuration.portStart,
                "portEnd" to configuration.portEnd,
                "sdkVersion" to configuration.sdkVersion,
            ),
        )
    }

    @JvmStatic
    @Synchronized
    fun stop() {
        server.getAndSet(null)?.stop()
        activeConfiguration = null
    }

    /**
     * Stop only the local WebSocketServer. Called by RemoteConnectionManager when the
     * remote connection is actually established. Does not affect the remote client.
     */
    @Synchronized
    internal fun stopLocalIfRunning() {
        server.getAndSet(null)?.stop()
        activeConfiguration = null
    }

    /** Restart local mode with the most recently requested local configuration. */
    @Synchronized
    internal fun resumeLocal(context: Context) {
        init(context, localConfigurationState.current())
    }

    @Synchronized
    internal fun currentBuiltinPlugins(): Set<FacetBuiltinPlugin> =
        installedBuiltinPlugins?.toSet() ?: FacetBuiltinPlugin.values().toSet()

    /** Latest business-side device identifier supplied by the integrating App. */
    @Synchronized
    internal fun currentApplicationDeviceId(): String? =
        localConfigurationState.current().applicationDeviceId?.trim()?.takeIf { it.isNotEmpty() }

    @Volatile
    private var appBuildId: String? = null

    /**
     * 产出这个包的 CI 构建标识，进快照元数据（`app.buildId`），拿它能回到那次构建的产物（安装包、
     * mapping、依赖清单）。由集成 App 给（例如读 MTL 写进包里的 `build_id`）；本地构建不要设。
     * 随时可设，下一次 `getDeviceInfo` 起生效；传 null / 空串清掉。
     */
    @JvmStatic
    fun setAppBuildId(buildId: String?) {
        appBuildId = buildId?.trim()?.takeIf { it.isNotEmpty() }
    }

    internal fun currentAppBuildId(): String? = appBuildId

    /** 当前是否因 Facet 连接而持续清除前台 Activity 的 window 级 `FLAG_SECURE`。 */
    internal fun windowSecureBypassEnabled(): Boolean = ActivityTracker.windowSecureBypassActive()

    /**
     * 开/关 window 级 `FLAG_SECURE` 绕过。**内存态**：连接后的初值为开，人工选择在进程内保留。
     *
     * 没有编译期授权位——SDK 装上即可用，宿主不需要写任何代码。连通后默认开启；人工写入
     * 仍走 `device-view` 权限档并进审计，最后一条连接断开时强制恢复（planning/214 修订）。
     */
    internal fun requestWindowSecureBypass(enabled: Boolean) = ActivityTracker.applyWindowSecureBypass(enabled)

    /** transport 报告一条已完成握手/鉴权的 Facet 控制通道进入或退出。 */
    internal fun reportScreenCaptureBypassConnection(source: String, connected: Boolean) {
        ActivityTracker.reportFacetConnection(source, connected)
        DesignModeState.setConnection(source, connected)
    }

    /** Whether design mode is on (planning 315; see [FacetDesignModeListener]). */
    @JvmStatic
    fun isDesignMode(): Boolean = DesignModeState.on

    /**
     * Be told when design mode turns on / off (main thread). If it is already on, the listener is called once right
     * away. App-side design-token recorders install their hooks only while it is on.
     */
    @JvmStatic
    fun addDesignModeListener(listener: FacetDesignModeListener) = DesignModeState.addListener(listener)

    @JvmStatic
    fun removeDesignModeListener(listener: FacetDesignModeListener) = DesignModeState.removeListener(listener)

    @JvmStatic
    fun registerViewDataProvider(provider: FacetViewDataProvider) {
        ViewDataProviderRegistry.register(provider)
    }

    /**
     * 注册在 onDraw 里命令式绘制内容（drawText/drawBitmap/drawRect/drawRoundRect）的自定义 View 类。
     * 注册后，抓取视图树时会用录制 Canvas 采集该类 View 的绘制内容，作为 virtual 子节点
     * 挂到宿主节点下（可在 Web 端选中/测距）。按 simpleName 沿继承链匹配，子类也命中。
     * 通用 SDK 默认不注册任何类；业务侧按需增补（如 `registerCustomDrawView("YKImageView")`）。
     */
    @JvmStatic
    fun registerCustomDrawView(simpleClassName: String) {
        com.facet.sdk.draw.CustomDrawRegistry.register(simpleClassName)
    }

    @JvmStatic
    fun mark(tag: String, params: Map<String, Any?> = emptyMap()) {
        EventStore.record(
            tag,
            buildMap {
                putAll(params)
                put("eventType", "anchor")
                put("anchorTag", tag)
            },
        )
    }

    @JvmStatic
    fun setLoginState(loggedIn: Boolean, userId: String?) {
        mark(
            "facet.loginState",
            buildMap {
                put("loggedIn", loggedIn)
                if (userId != null) put("userId", userId)
            },
        )
    }

    // MARK: - Remote Connection

    /**
     * Connect to a remote Facet server while keeping local mode available.
     * Config is persisted; app restarts within TTL auto-reconnect.
     */
    @JvmStatic
    @Synchronized
    fun connectRemote(
        context: Context,
        host: String,
        port: Int,
        pairCode: String,
        ttlSeconds: Long,
    ) {
        ActivityTracker.install(context.applicationContext)
        val manager = RemoteConnectionManager.getInstance(context)
        manager.connect(host, port, pairCode, ttlSeconds)
        EventStore.record("facet.sdk.remoteStarted", mapOf(
            "host" to host,
            "port" to port,
            "ttl" to ttlSeconds,
        ))
    }

    /**
     * Disconnect from the remote server and clear persisted config.
     */
    @JvmStatic
    @Synchronized
    fun disconnectRemote(context: Context) {
        RemoteConnectionManager.getInstance(context).disconnect()
    }

    /**
     * Handle a Remote Launch URI from the App's registered scheme handler. Both the
     * canonical `facet://connect?...` route and integrating-App custom routes are supported.
     */
    @JvmStatic
    @Synchronized
    fun handleRemoteUri(context: Context, uri: android.net.Uri) {
        ActivityTracker.install(context.applicationContext)
        RemoteConnectionManager.getInstance(context).handleUri(uri)
    }

}

internal class LocalConfigurationState(
    initial: FacetConfiguration = FacetConfiguration(),
) {
    private var configuration = initial

    fun record(configuration: FacetConfiguration) {
        this.configuration = configuration
    }

    fun current(): FacetConfiguration = configuration
}

internal object ActivityTracker : Application.ActivityLifecycleCallbacks, android.content.ComponentCallbacks {
    private val installed = AtomicBoolean(false)
    private val current = AtomicReference<WeakReference<Activity>?>()
    private val startedCount = java.util.concurrent.atomic.AtomicInteger(0)
    var onBackground: (() -> Unit)? = null
    var onForeground: (() -> Unit)? = null
    var onActivityResumedCallback: ((Activity) -> Unit)? = null
    @Volatile private var windowSecureBypassEnabled = false
    private val secureWindowGuard = WindowSecureFlagGuard<Activity, ViewTreeObserver.OnPreDrawListener>(
        clearSecureFlag = ::clearSecureFlag,
        restoreSecureFlag = ::restoreSecureFlag,
        addBeforeDrawListener = { activity, beforeDraw ->
            val listener = ViewTreeObserver.OnPreDrawListener {
                beforeDraw()
                true
            }
            try {
                activity.window.decorView.viewTreeObserver
                    .takeIf { it.isAlive }
                    ?.addOnPreDrawListener(listener)
            } catch (e: Exception) {
                Log.w("FacetSDK", "windowSecureBypass observer install failed", e)
            }
            listener
        },
        removeBeforeDrawListener = { activity, listener ->
            try {
                activity.window.decorView.viewTreeObserver
                    .takeIf { it.isAlive }
                    ?.removeOnPreDrawListener(listener)
            } catch (e: Exception) {
                Log.w("FacetSDK", "windowSecureBypass observer removal failed", e)
            }
        },
    )
    private val screenCaptureBypassState = ConnectionBoundScreenCaptureBypassState(
        onEffectiveChange = ::applyEffectiveWindowSecureBypass,
    )

    /** @return true 表示这次真的清掉了一个已置位的 flag（供 guard 决定停止时要不要还回去）。 */
    private fun clearSecureFlag(activity: Activity): Boolean {
        try {
            if (activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0) {
                activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                return true
            }
        } catch (e: Exception) {
            Log.w("FacetSDK", "windowSecureBypass clear failed", e)
        }
        return false
    }

    /** 只在 guard 记得「清过」时被调用，所以这里无条件置回，不必再判宿主原状。 */
    private fun restoreSecureFlag(activity: Activity) {
        try {
            activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } catch (e: Exception) {
            Log.w("FacetSDK", "windowSecureBypass restore failed", e)
        }
    }

    /**
     * Keep clearing FLAG_SECURE before draws while the foreground Activity is resumed. Players
     * often add the flag after onResume, so a one-shot lifecycle callback is insufficient.
     *
     * 只接受连接态与人工选择组合后的 effective 值；这里不再重复判连接——两处判会漂。
     */
    /** 当前是否正在绕过（供 GET 回读）。 */
    fun windowSecureBypassActive(): Boolean = windowSecureBypassEnabled

    fun applyWindowSecureBypass(enabled: Boolean) {
        val snapshot = screenCaptureBypassState.setRequested(enabled)
        EventStore.record(
            "facet.windowSecureBypass.requested",
            mapOf(
                "requested" to snapshot.requested,
                "enabled" to snapshot.effective,
                "connectionCount" to snapshot.connectionCount,
            ),
        )
    }

    fun reportFacetConnection(source: String, connected: Boolean) {
        val snapshot = screenCaptureBypassState.setConnection(source, connected)
        EventStore.record(
            "facet.windowSecureBypass.connectionChanged",
            mapOf(
                "source" to source,
                "connected" to connected,
                "requested" to snapshot.requested,
                "enabled" to snapshot.effective,
                "connectionCount" to snapshot.connectionCount,
            ),
        )
    }

    private fun applyEffectiveWindowSecureBypass(enabled: Boolean) {
        windowSecureBypassEnabled = enabled
        val activity = currentActivity()
        if (activity != null) {
            activity.runOnUiThread { secureWindowGuard.setEnabled(windowSecureBypassEnabled) }
        } else {
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                secureWindowGuard.setEnabled(windowSecureBypassEnabled)
            }
        }
    }

    fun install(context: Context) {
        // 同样要兜 attachBaseContext 时序：那时 `applicationContext` 是 null，只看它会
        // 静默 return，于是生命周期/组件回调**永远不安装**——比崩溃更难查（没有任何日志，
        // 只是后续 currentActivity() 恒为 null）。此刻传进来的 `context` 自己就是
        // Application 实例，直接认它。
        val app = (context.applicationContext ?: context) as? Application ?: return
        appContext.set(app)
        if (installed.compareAndSet(false, true)) {
            app.registerActivityLifecycleCallbacks(this)
            // planning/208：接旋转与 density 变化。多窗口 resize 收不到，靠 decorView layout 监听补。
            app.registerComponentCallbacks(this)
        }
    }

    fun currentActivity(): Activity? = current.get()?.get()

    fun applicationState(): Int = androidApplicationState(startedCount.get())

    override fun onActivityResumed(activity: Activity) {
        current.set(WeakReference(activity))
        secureWindowGuard.setEnabled(windowSecureBypassEnabled)
        secureWindowGuard.onResumed(activity)
        onActivityResumedCallback?.invoke(activity)
        // 后台期间窗口可能被改过，回前台补一次采样；同时开始盯 layout 变化。
        attachLayoutListener(activity)
        scheduleGeometryPush("resumed")
        recordLifecycle("foreground", activity, "onActivityResumed")
    }

    override fun onActivityStarted(activity: Activity) {
        if (current.get()?.get() == null) {
            current.set(WeakReference(activity))
        }
        if (startedCount.incrementAndGet() == 1) {
            broadcastApplicationState("foreground", activity, "onActivityStarted")
            onForeground?.invoke()
        }
        recordLifecycle("foreground", activity, "onActivityStarted")
    }

    override fun onActivityDestroyed(activity: Activity) {
        secureWindowGuard.onDestroyed(activity)
        detachLayoutListener(activity)
        if (current.get()?.get() === activity) {
            current.set(null)
        }
    }

    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
    override fun onActivityPaused(activity: Activity) {
        secureWindowGuard.onPaused(activity)
        detachLayoutListener(activity)
        recordLifecycle("foreground", activity, "onActivityPaused")
    }
    override fun onActivityStopped(activity: Activity) {
        val count = startedCount.updateAndGet { value -> (value - 1).coerceAtLeast(0) }
        if (current.get()?.get() === activity) {
            current.set(null)
        }
        if (count == 0 && !activity.isChangingConfigurations) {
            broadcastApplicationState("background", activity, "onActivityStopped")
            onBackground?.invoke()
        }
        recordLifecycle(
            if (activity.isChangingConfigurations) "configuration" else "background",
            activity,
            "onActivityStopped",
        )
    }
    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit

    private fun broadcastApplicationState(phase: String, activity: Activity, source: String) {
        DevicePluginRuntime.broadcastTransportEvent(
            "applicationStateChanged",
            applicationStateChangedEvent(phase, activity.javaClass.name, source),
        )
    }

    // ── planning/208：显示屏 / 窗口几何变更推送 ────────────────────────────────
    private val GEOMETRY_TOKEN = Any()
    private val appContext = AtomicReference<Application?>()
    private val lastGeometry = AtomicReference<GeometrySample?>(null)
    private val geometryHandler by lazy { android.os.Handler(android.os.Looper.getMainLooper()) }
    private val layoutListeners = java.util.WeakHashMap<Activity, android.view.View.OnLayoutChangeListener>()

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        scheduleGeometryPush("configuration")
    }

    override fun onLowMemory() = Unit

    /**
     * 旋转会连发多次 configuration 回调、拖 resize 把手会刷一串 layout 回调，所以统一去抖，
     * 并且只有采样确实变了才发。
     */
    private fun scheduleGeometryPush(source: String) {
        geometryHandler.removeCallbacksAndMessages(GEOMETRY_TOKEN)
        geometryHandler.postAtTime({ pushGeometryIfChanged(source) }, GEOMETRY_TOKEN, android.os.SystemClock.uptimeMillis() + 200L)
    }

    private fun pushGeometryIfChanged(source: String) {
        val context = appContext.get() ?: return
        val density = hostDensity()
        val displayPx = readDisplaySizePx(context) ?: return
        val screen = displaySizeDp(displayPx.first, displayPx.second, density) ?: return
        val window = currentActivity()?.let { activity ->
            val root = activity.window?.decorView ?: return@let null
            val location = IntArray(2)
            root.getLocationOnScreen(location)
            windowFrameDp(location, root.width, root.height, density)
        }
        val next = GeometrySample(screen = screen, density = density, window = window)
        if (!geometryChanged(lastGeometry.get(), next)) return
        lastGeometry.set(next)
        DevicePluginRuntime.broadcastTransportEvent(
            "deviceGeometryChanged",
            deviceGeometryChangedEvent(screen, density, window, source),
        )
    }

    /**
     * 多窗口 resize 只改 Activity config，Application 级 `onConfigurationChanged` 收不到，
     * 所以要盯 decorView 的 layout 变化。
     */
    private fun attachLayoutListener(activity: Activity) {
        if (layoutListeners.containsKey(activity)) return
        val root = activity.window?.decorView ?: return
        val listener = android.view.View.OnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
            if (left != oldLeft || top != oldTop || right != oldRight || bottom != oldBottom) {
                scheduleGeometryPush("layout")
            }
        }
        root.addOnLayoutChangeListener(listener)
        layoutListeners[activity] = listener
    }

    private fun detachLayoutListener(activity: Activity) {
        val listener = layoutListeners.remove(activity) ?: return
        runCatching { activity.window?.decorView?.removeOnLayoutChangeListener(listener) }
    }

    private fun recordLifecycle(phase: String, activity: Activity, source: String) {
        EventStore.record(
            "facet.lifecycle",
            mapOf(
                "phase" to phase,
                "source" to source,
                "activity" to activity.javaClass.name,
            ),
        )
    }
}
