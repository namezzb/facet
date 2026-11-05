package com.facet.sdk.draw

import android.graphics.Color
import android.os.Build
import android.text.Layout
import android.text.SpannableString
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextPaint
import android.text.style.ForegroundColorSpan
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Test

/** RecordingCanvas 录得到 Layout 画的字：纯文本走 drawText，带样式的行走 TextLine → drawTextRun。 */
class RecordingCanvasTest {
    private fun draw(text: CharSequence): List<DrawOp.Text> {
        val paint = TextPaint(TextPaint.ANTI_ALIAS_FLAG).apply { textSize = 36f; color = Color.WHITE }
        @Suppress("DEPRECATION")
        val layout = StaticLayout(text, paint, 600, Layout.Alignment.ALIGN_NORMAL, 1f, 0f, false)
        val canvas = RecordingCanvas(600, layout.height)
        layout.draw(canvas)
        return canvas.ops.filterIsInstance<DrawOp.Text>()
    }

    @Test
    fun plainLayoutTextIsRecorded() {
        val ops = draw("确认关注")
        assertEquals(listOf("确认关注"), ops.map { it.text })
        assertEquals(36f, ops.single().textSizePx)
        assertEquals(Color.WHITE, ops.single().color)
    }

    @Test
    fun spannedLayoutTextGoesThroughDrawTextRunAndIsRecorded() {
        assumeTrue(Build.VERSION.SDK_INT >= 23)
        // Weex WXTextView 画的是带 span 的 StaticLayout：两段颜色各录一条
        val text = SpannableString("开通SVIP免费看").apply {
            setSpan(ForegroundColorSpan(0xFFFFDD9A.toInt()), 0, 6, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        val ops = draw(text)
        assertEquals("开通SVIP免费看", ops.joinToString("") { it.text })
        assertEquals(0xFFFFDD9A.toInt(), ops.first().color)
        assertEquals(Color.WHITE, ops.last().color)
        assertEquals(36f, ops.first().textSizePx)
    }

    @Test
    fun spannableStringBuilderIsRecordedOnce() {
        assumeTrue(Build.VERSION.SDK_INT >= 23)
        // SpannableStringBuilder 实现了 GraphicsOperations：框架让它回调画布的 char[] 重载，那一下不能再录
        val paint = TextPaint(TextPaint.ANTI_ALIAS_FLAG).apply { textSize = 36f }
        val canvas = RecordingCanvas(600, 100)
        val text = SpannableStringBuilder("确认关注")
        canvas.drawTextRun(text, 0, text.length, 0, text.length, 0f, 40f, false, paint)
        canvas.drawText(text, 0, text.length, 0f, 80f, paint)
        assertEquals(listOf("确认关注", "确认关注"), canvas.ops.filterIsInstance<DrawOp.Text>().map { it.text })

        val styled = SpannableStringBuilder("开通SVIP免费看").apply {
            setSpan(ForegroundColorSpan(0xFFFFDD9A.toInt()), 0, 6, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        assertEquals("开通SVIP免费看", draw(styled).joinToString("") { it.text })
    }
}
