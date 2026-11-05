package com.facet.sdk

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.os.Build
import android.view.View
import android.view.WindowInsets

/**
 * 软键盘视觉占位:应用内渲染(getScreenshot / View.draw LiveView)捕不到跨进程 IME,
 * 键盘可见时在其区域画纯色占位块 + 文字(不画键格,避免 vision model 误判可点键)。
 * 坐标均为像素。MediaProjection 帧已含真实键盘,调用方负责 gate,不在此绘制。
 */
internal object KeyboardOverlay {

    /**
     * 键盘高度的出处(planning/310 §17.41)。合成节点照样是 occluder —— 这里只说明那个
     * 矩形是**系统报的**还是**重建出来的**,不参与是否遮挡的判定。
     */
    enum class FrameSource(val wire: String) {
        /** `WindowInsets.Type.ime()` —— 系统自己给的输入法 inset,不是推断。 */
        IME_INSETS("android-ime-insets"),
        /** 可见显示区差值 + 15% 阈值。是重建,阈值两边都可能骑上去(见 imeBottomPxFallback)。 */
        VISIBLE_FRAME_DIFF("android-visible-frame-diff"),
    }

    data class ImeBottom(val px: Int, val source: FrameSource)

    /** 软键盘(IME)遮挡的底部高度及其出处;不可见返回 null。 */
    fun imeBottom(root: View): ImeBottom? {
        // API 30+ 首选 ime insets(精确)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val ime = root.rootWindowInsets?.getInsets(WindowInsets.Type.ime())?.bottom ?: 0
            if (ime > 0) return ImeBottom(ime, FrameSource.IME_INSETS)
            // 某些 OEM 上 R+ 也可能读不到 ime type,继续走兜底
        }
        val fallback = imeBottomPxFallback(root)
        return if (fallback > 0) ImeBottom(fallback, FrameSource.VISIBLE_FRAME_DIFF) else null
    }

    /** 只要高度的调用方(画占位块)用这个;要出处的走 [imeBottom]。 */
    fun imeBottomPx(root: View): Int = imeBottom(root)?.px ?: 0

    /**
     * 兜底(含 API<30 及 ime insets 读不到的 OEM):可见显示区底部到内容底部的差即键盘高。
     * ADJUST_RESIZE 下 getWindowVisibleDisplayFrame.bottom = 键盘顶部;键盘下时该差 = 导航栏,
     * 用高度阈值(15%)滤掉。
     */
    private fun imeBottomPxFallback(root: View): Int {
        if (root.height <= 0) return 0
        val visible = Rect()
        root.getWindowVisibleDisplayFrame(visible)
        val loc = IntArray(2)
        root.getLocationOnScreen(loc)
        val covered = (loc[1] + root.height) - visible.bottom
        val threshold = (root.height * 0.15f).toInt()
        return if (covered > threshold) covered else 0
    }

    /** 在 [0,top]–[right,bottom] 像素矩形画占位块。density 用于文字尺寸。 */
    fun draw(canvas: Canvas, top: Float, right: Float, bottom: Float, density: Float) {
        val fill = Paint().apply {
            color = Color.rgb(0x2B, 0x2E, 0x33)
            style = Paint.Style.FILL
            isAntiAlias = true
        }
        canvas.drawRect(0f, top, right, bottom, fill)
        val stroke = Paint().apply {
            color = Color.rgb(0x50, 0x54, 0x5A)
            style = Paint.Style.STROKE
            strokeWidth = 1f
            isAntiAlias = true
        }
        canvas.drawRect(0.5f, top + 0.5f, right - 0.5f, bottom - 0.5f, stroke)
        val label = Paint().apply {
            color = Color.rgb(0xC8, 0xCC, 0xD2)
            textSize = 15f * (if (density > 0f) density else 1f)
            textAlign = Paint.Align.CENTER
            isAntiAlias = true
        }
        val cx = right / 2f
        val cy = top + (bottom - top) / 2f - (label.descent() + label.ascent()) / 2f
        canvas.drawText("⌨ 软键盘 keyboard", cx, cy, label)
    }
}
