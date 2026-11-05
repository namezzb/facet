package com.facet.sdk

import android.annotation.SuppressLint
import android.os.Build
import android.view.View
import android.widget.ProgressBar
import android.widget.RatingBar
import androidx.annotation.Keep
import java.util.concurrent.CopyOnWriteArrayList

/** A numeric value and its bounds, in the same units (for example seconds or stars). */
@Keep
data class RangeValue(val current: Double, val min: Double, val max: Double)

/**
 * Explicit opt-in for custom range controls. Called on the UI thread during capture.
 * Read cached properties only; do not traverse views, initialize accessibility nodes or perform IO.
 */
@Keep
interface RangeValueReader {
    fun read(view: View): RangeValue?
}

/**
 * Host adapters register only the custom control classes they own. Close to unregister.
 * This process-wide registry strongly retains readers. Prefer one stateless reader per class;
 * a scoped registration must be closed with its owner and must not capture an Activity/View.
 */
@Keep
object RangeValueRegistry {
    private class Registration(val type: Class<out View>, val reader: RangeValueReader)
    private val readers = CopyOnWriteArrayList<Registration>()

    @JvmStatic
    fun register(type: Class<out View>, reader: RangeValueReader): AutoCloseable {
        val registration = Registration(type, reader)
        readers.add(registration)
        return AutoCloseable { readers.remove(registration) }
    }

    internal fun readerFor(view: View): RangeValueReader? =
        readers.lastOrNull { it.type.isInstance(view) }?.reader
}

/**
 * Never probe every View via onInitializeAccessibilityNodeInfo: on OCE-AN10 this entered
 * findLabelForView / findViewByPredicateTraversal for each node, blocking the main thread
 * long enough to cause the 2026-10-10 11:16 input-dispatch ANR. This applies to minimal
 * captures too. Custom controls must opt in instead of invoking arbitrary accessibility code.
 */
// Production uses Build.VERSION.SDK_INT; the explicit sdkInt guard is injectable for tests.
@SuppressLint("NewApi")
internal fun extractRangeValue(view: View, sdkInt: Int = Build.VERSION.SDK_INT): String? {
    return try {
        val reader = RangeValueRegistry.readerFor(view)
        val range = if (reader != null) {
            reader.read(view)
        } else when (view) {
            // RatingBar inherits ProgressBar; its public unit is stars, not internal progress steps.
            is RatingBar -> RangeValue(view.rating.toDouble(), 0.0, view.numStars.toDouble())
            is ProgressBar -> if (view.isIndeterminate) null else RangeValue(
                view.progress.toDouble(),
                if (sdkInt >= 26) view.min.toDouble() else 0.0,
                view.max.toDouble(),
            )
            else -> null
        }
        range?.let { formatRangeValue(it) }
    } catch (error: HierarchyCaptureTimeout) {
        throw error
    } catch (_: Exception) {
        // A failed custom reader is unknown, never a fabricated zero or an accessibility fallback.
        null
    }
}

internal fun formatRangeValue(range: RangeValue): String? {
    if (!range.current.isFinite() || !range.min.isFinite() || !range.max.isFinite() || range.min > range.max) return null
    fun number(value: Double): String = java.math.BigDecimal.valueOf(value)
        .setScale(2, java.math.RoundingMode.HALF_UP).stripTrailingZeros().toPlainString()
    return "${number(range.current)}/${number(range.min)}..${number(range.max)}"
}
