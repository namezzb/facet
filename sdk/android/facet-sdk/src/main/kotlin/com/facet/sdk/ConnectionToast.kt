package com.facet.sdk

import android.content.Context
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast

internal object ConnectionToast {
    enum class Mode(val label: String) {
        LOCAL("本地"),
        REMOTE("远程"),
    }

    /** 带操作的浮层停留时长。远长于系统 Toast 的 LENGTH_LONG，否则按钮来不及点。 */
    const val ACTIONABLE_DURATION_MS = 8_000L

    /**
     * 该不该给「断开连接」。
     *
     * 只有远程连接**接通时**才给：
     * - 本地连接（USB / 局域网直连）不经 relay，断开无从谈起，给了是死键；
     * - 已断开的提示再给「断开」也多余。
     */
    fun shouldOfferDisconnect(connected: Boolean, mode: Mode): Boolean =
        connected && mode == Mode.REMOTE

    fun show(
        context: Context,
        connected: Boolean,
        mode: Mode,
        remoteHost: String? = null,
    ) {
        val appContext = context.applicationContext
        val message = buildString {
            append("Facet ")
            append(mode.label)
            append("连接")
            append(if (connected) "已接通" else "已断开")
            append('\n')
            append("设备: ")
            append(AndroidDeviceIdentity.displayModel(Build.MODEL))
            append('\n')
            append("ID: ")
            append(StableDeviceId.get(appContext))
            if (!remoteHost.isNullOrBlank()) {
                append('\n')
                append("Server: ")
                append(remoteHost)
            }
        }
        if (shouldOfferDisconnect(connected, mode)) {
            // 系统 Toast 挂不了交互（Android 11+ 连自定义 view 都禁了），所以带按钮时改成往当前
            // Activity 的 decorView 贴一层浮层。拿不到 Activity（应用在后台等）就退回纯文本 Toast，
            // 至少提示不丢。
            showActionable(
                appContext = appContext,
                message = message,
                actionTitle = "断开连接",
                onAction = { Facet.disconnectRemote(appContext) },
            )
            return
        }
        showMessage(appContext, message)
    }

    fun showRemoteFailure(
        context: Context,
        remoteHost: String?,
    ) {
        val appContext = context.applicationContext
        val message = remoteFailureMessage(
            deviceModel = AndroidDeviceIdentity.displayModel(Build.MODEL),
            stableDeviceId = StableDeviceId.get(appContext),
            remoteHost = remoteHost,
        )
        showMessage(appContext, message)
    }

    internal fun remoteFailureMessage(
        deviceModel: String,
        stableDeviceId: String,
        remoteHost: String?,
    ): String = buildString {
        append("Facet 远程连接失败")
        append('\n')
        append("设备: ")
        append(deviceModel)
        append('\n')
        append("ID: ")
        append(stableDeviceId)
        if (!remoteHost.isNullOrBlank()) {
            append('\n')
            append("Server: ")
            append(remoteHost)
        }
        append('\n')
        append("请检查网络、企业 VPN 或二维码后重试")
    }

    private fun showMessage(appContext: Context, message: String) {
        Handler(Looper.getMainLooper()).post {
            Toast.makeText(appContext, message, Toast.LENGTH_LONG).show()
        }
    }

    /** 浮层的 view id，用来在重复弹出时先清掉上一个，避免叠罗汉。 */
    private val overlayTag = "facet.connection.toast".hashCode()

    private fun showActionable(
        appContext: Context,
        message: String,
        actionTitle: String,
        onAction: () -> Unit,
    ) {
        Handler(Looper.getMainLooper()).post {
            val activity = ActivityTracker.currentActivity()
            if (activity == null || activity.isFinishing) {
                showMessage(appContext, message)
                return@post
            }
            val root = try {
                activity.window?.decorView as? ViewGroup
            } catch (e: Exception) {
                Log.w("FacetSDK", "connection toast: decorView unavailable", e)
                null
            }
            if (root == null) {
                showMessage(appContext, message)
                return@post
            }

            root.findViewWithTag<View>(overlayTag)?.let(root::removeView)

            val density = activity.resources.displayMetrics.density
            fun dp(value: Int): Int = (value * density).toInt()

            val panel = LinearLayout(activity).apply {
                tag = overlayTag
                orientation = LinearLayout.VERTICAL
                setPadding(dp(14), dp(10), dp(14), dp(10))
                background = GradientDrawable().apply {
                    cornerRadius = dp(10).toFloat()
                    setColor(Color.argb(209, 0, 0, 0))
                }
            }
            panel.addView(TextView(activity).apply {
                text = message
                setTextColor(Color.WHITE)
                textSize = 13f
            })
            panel.addView(Button(activity).apply {
                text = actionTitle
                setTextColor(Color.WHITE)
                textSize = 13f
                background = GradientDrawable().apply {
                    cornerRadius = dp(6).toFloat()
                    setColor(Color.rgb(217, 66, 61))
                }
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = dp(8) }
                setOnClickListener {
                    (panel.parent as? ViewGroup)?.removeView(panel)
                    onAction()
                }
            })

            root.addView(panel, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
            ).apply {
                gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
                topMargin = dp(48)
                leftMargin = dp(16)
                rightMargin = dp(16)
            })

            Handler(Looper.getMainLooper()).postDelayed({
                (panel.parent as? ViewGroup)?.removeView(panel)
            }, ACTIONABLE_DURATION_MS)
        }
    }
}
