package com.facet.sdk.paint

import android.content.Context
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.Debug
import android.os.SystemClock
import android.view.View
import android.graphics.drawable.Drawable
import dalvik.system.BaseDexClassLoader
import androidx.annotation.Keep

/** Read-only inspection for debuggable app processes; release processes retain unknown facts. */
@Keep
internal object AndroidPaintInspector {
    @Volatile var status: String = "not-initialized"
        private set
    @Volatile var initializationMs: Long = 0
        private set

    @Synchronized fun initialize(context: Context) {
        if (status != "not-initialized") return
        if (Build.VERSION.SDK_INT < 28 || context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) {
            status = "debuggable-jvmti-unavailable"
            return
        }
        val started = SystemClock.elapsedRealtime()
        status = try {
            val loader = javaClass.classLoader as? BaseDexClassLoader
            val library = loader?.findLibrary("facet_paint_inspector")
            if (library == null) "inspection-library-unavailable"
            else {
                System.loadLibrary("facet_paint_inspector")
                // Installed APK paths contain '=' padding. attachJvmtiAgent
                // reserves '=' for options; resolve the soname in this loader's
                // native namespace instead of passing that installed path.
                Debug.attachJvmtiAgent("libfacet_paint_inspector.so", null, loader)
                "jvmti-read-only"
            }
        } catch (error: Throwable) { "jvmti-attach-unavailable:${error.javaClass.simpleName}:${error.message?.take(160)}" }
        initializationMs = SystemClock.elapsedRealtime() - started
    }

    /** 0=unknown, 1=absent, 2=present (contents have not been certified). */
    fun overlayState(view: View): Int = if (status != "jvmti-read-only") 0 else try {
        nativeOverlayState(view)
    } catch (_: Throwable) { 0 }

    @JvmStatic private external fun nativeOverlayState(view: View): Int
    fun decorDrawables(view: View): Array<Drawable?>? = if (status != "jvmti-read-only") null else try {
        nativeDecorDrawables(view)
    } catch (_: Throwable) { null }
    @JvmStatic private external fun nativeDecorDrawables(view: View): Array<Drawable?>?

    /**
     * Exact InputDispatcher channel identity, not a title or enumeration-order guess.
     * Debuggable processes only; [AndroidWindowIdentity] carries the public-API fallback key.
     */
    fun windowChannelName(view: View): String? = if (status != "jvmti-read-only") null else try {
        nativeWindowChannelName(view)?.takeIf { it.isNotBlank() }
    } catch (_: Throwable) { null }
    @JvmStatic private external fun nativeWindowChannelName(view: View): String?
    fun touchListenerState(view: View): Int = if (status != "jvmti-read-only") 0 else try {
        nativeTouchListenerState(view)
    } catch (_: Throwable) { 0 }
    @JvmStatic private external fun nativeTouchListenerState(view: View): Int
}
