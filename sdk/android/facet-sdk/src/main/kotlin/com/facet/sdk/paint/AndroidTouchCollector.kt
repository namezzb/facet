package com.facet.sdk.paint

import android.app.Activity
import android.os.Build
import android.view.MotionEvent
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject

/** Static fresh-finger-down semantics, independent of GPU effects/alpha. Never dispatches input. */
internal object AndroidTouchCollector {
    fun collect(view: View, children: List<Int>, origin: IntArray): JSONObject {
        fun gap(reason: String) = JSONObject().put("state", "unknown").put("reason", reason)
        return try {
            if (Build.VERSION.SDK_INT < 29 || !view.isAttachedToWindow) return gap("touch-api-or-attachment-unavailable")
            val cls = view.javaClass
            val decor = cls.name == "com.android.internal.policy.DecorView" && cls.classLoader === View::class.java.classLoader
            if (cls != View::class.java && cls != FrameLayout::class.java && cls != LinearLayout::class.java && cls != TextView::class.java && !decor) return gap("custom-touch-dispatch")
            if (decor) {
                val activity = com.facet.sdk.ActivityTracker.currentActivity() ?: return gap("window-callback-unobserved")
                var callback = activity.window.callback
                var depth = 0
                while (callback is com.facet.sdk.PassiveWindowCallback && depth++ < 16) callback = callback.delegate
                if (activity.window.decorView !== view || callback !== activity ||
                    activity.javaClass.getMethod("dispatchTouchEvent", MotionEvent::class.java).declaringClass != Activity::class.java ||
                    activity.javaClass.getMethod("onUserInteraction").declaringClass != Activity::class.java) return gap("custom-window-touch-dispatch")
            }
            if (view.filterTouchesWhenObscured || view.touchDelegate != null || view.animation != null) return gap("touch-filter-delegate-or-animation")
            if (AndroidPaintInspector.touchListenerState(view) != 1) return gap("touch-listener-unobserved-or-custom")
            if (AndroidCompositingCollector.localToScreen(view, origin).state != "known") return gap("touch-transform-unobserved")
            val order = AndroidPaintCollector.childOrder(view, children)
            if (order.state != "known") return gap("touch-child-order-unobserved")
            JSONObject().put("state", "known").put("collector", "android-view")
                .put("childOrder", JSONArray(order.value))
                .put("consumesDown", view.isClickable || view.isLongClickable || view.isContextClickable)
        } catch (_: Throwable) { gap("touch-read-failed") }
    }
}
