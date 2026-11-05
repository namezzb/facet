package com.facet.sdk.paint

import android.view.View
import android.view.WindowManager
import org.json.JSONObject

/**
 * 窗口在 InputDispatcher 侧的身份锚点，交给网关和 `dumpsys input` 的窗口行对齐。
 *
 * `channelName` 是逐字相等的主键，但读它要走 ViewRootImpl 的隐藏字段，只有 debuggable
 * 进程的 JVM TI 通路拿得到——release 宿主一律没有，整份 inputWindows 就此作废。所以这里
 * 再带一组**纯公共 API 的联合键**：`dumpsys input` 的窗口名就是 `<hash> <LayoutParams
 * 标题>`，配上 ownerPid、displayId 与窗口的物理像素 frame，足以在网关侧唯一定位。
 *
 * 标题单独拿来当主键是不够的（同一进程可以开出两个同标题窗口），所以歧义由网关用 frame
 * 收敛，收敛不到唯一就判 gap —— 这里只负责把事实报全，不做任何取第一个的猜测。
 *
 * frame 用物理像素而不是 dp：`touchableRegion` 也是物理像素，两边整数逐位比较，不引入
 * 缩放与取整的判断余地。
 */
internal object AndroidWindowIdentity {
    fun collect(view: View): JSONObject? = try {
        if (!view.isAttachedToWindow) null else {
            val json = JSONObject()
                .put("ownerPid", android.os.Process.myPid())
                .put("displayId", view.display?.displayId ?: -1)
            AndroidPaintInspector.windowChannelName(view)?.let { json.put("channelName", it) }
            (view.layoutParams as? WindowManager.LayoutParams)?.title?.toString()
                ?.takeIf { it.isNotBlank() }?.let { json.put("title", it) }
            if (view.width > 0 && view.height > 0) {
                val location = IntArray(2)
                view.getLocationOnScreen(location)
                json.put(
                    "framePx",
                    JSONObject()
                        .put("x", location[0])
                        .put("y", location[1])
                        .put("width", view.width)
                        .put("height", view.height),
                )
            }
            // 一个锚点都没有的窗口不上报：网关那边「没有身份」与「身份对不上」是两回事。
            if (json.has("channelName") || json.has("title")) json else null
        }
    } catch (_: Throwable) { null }
}
