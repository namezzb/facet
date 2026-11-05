package com.facet.sdk.webview

import android.view.View
import android.view.ViewGroup
import com.facet.sdk.ViewTreeChangeEmitter
import java.util.WeakHashMap

/**
 * planning/335 —— WebView 的「界面树变了」信号。
 *
 * DOM 变化不走 View 的布局回调，原生布局信号看不见；服务端的自校准会把这台设备判成「信号瞎了」、
 * 退回定时轮询——不变慢，但也省不了帧。这里在页面里挂一个 `MutationObserver`，经 JS 桥调
 * [ViewTreeChangeEmitter.noteChange]，与布局信号共用原生节流与推送。
 *
 * **在哪儿装**：桥由 kernel adapter 提供（[WebViewEngineAdapter.installChangeSignal]），每个 WebView 只装一次，
 * 布局信号时就扫（[scan]），越早越好；观察脚本在 [FacetWebViewCollector] 每次 prefetch 时评估（幂等），
 * wait 的第一帧必然走 prefetch。
 *
 * **已知限制**：系统 WebView 的 `addJavascriptInterface` 只对**下一次页面加载**生效——桥装上之前就已提交的
 * 那一页收不到信号（脚本发现桥不在就不挂，下一页再挂），由服务端自校准兜住。androidx.webkit 的
 * `addWebMessageListener` 同样只对后续导航生效，且会引入依赖，故不用。
 */
object WebViewChangeSignal {

    /** 页面里能看见的桥对象名。 */
    const val BRIDGE_NAME = "facetDomSignal"

    /**
     * 页面里的观察脚本（与 iOS `WebViewChangeSignal.observerScript` 同一段逻辑，只有桥不同）：
     * 首沿 + 100ms 尾沿节流，少过桥；SDK 自己的高亮浮层（`data-facet-highlight`）引起的变化不算。
     * 桥不在时不挂、也不立幂等标记，下一次 prefetch 再试。
     */
    val SCRIPT: String = """
        (function(){
          if (window.__facetDomSignal) return;
          var bridge = window.$BRIDGE_NAME;
          if (!bridge || !bridge.changed) return;
          var post = function(){ try { bridge.changed(); } catch (e) {} };
          var last = 0, trailing = null;
          var fire = function(){
            if (trailing) return;
            var now = Date.now();
            if (now - last >= 100) { last = now; post(); return; }
            trailing = setTimeout(function(){ trailing = null; last = Date.now(); post(); }, 100 - (now - last));
          };
          var ours = function(n){
            for (; n; n = n.parentNode) {
              if (n.nodeType === 1 && n.hasAttribute('data-facet-highlight')) return true;
            }
            return false;
          };
          var mo = new MutationObserver(function(records){
            for (var i = 0; i < records.length; i++) {
              var r = records[i];
              if (ours(r.target)) continue;
              var mine = r.addedNodes.length + r.removedNodes.length > 0;
              for (var j = 0; mine && j < r.addedNodes.length; j++) if (!ours(r.addedNodes[j])) mine = false;
              for (var k = 0; mine && k < r.removedNodes.length; k++) if (!ours(r.removedNodes[k])) mine = false;
              if (!mine) { fire(); return; }
            }
          });
          mo.observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
          window.__facetDomSignal = mo;
          post();
        })();
    """.trimIndent()

    private const val SCAN_MIN_INTERVAL_MS = 500L

    private val bridged = WeakHashMap<View, Boolean>()
    private var lastScanAt = 0L
    private var trailingScan = false

    /** 主线程调用；幂等。装桥（首次）+ 在当前文档挂观察脚本。 */
    fun install(adapter: WebViewEngineAdapter, view: View) {
        ensureBridge(adapter, view)
        adapter.evaluateJavascript(view, SCRIPT) { }
    }

    /**
     * 布局信号到来时顺手找新出现的 WebView、**只装桥**。桥只对下一次页面加载生效，所以装得越早越好：
     * 典型流程是 Activity 起来、WebView 先布局、页面随后才提交，这时装上的桥对这一页就有效。
     * 观察脚本仍由 prefetch 时的 [install] 挂（那时页面才可能已经加载）。
     * 热路径：最多每 500ms 走一遍树；`adapterFor` 先按类名判断，不做反射。
     */
    fun scan(root: View, now: Long) {
        val since = now - lastScanAt
        if (since < SCAN_MIN_INTERVAL_MS) {
            // 窗口内被跳过的那次布局可能正是 WebView 加进来的那一刻：补一次尾沿，别漏。
            if (!trailingScan) {
                trailingScan = true
                root.postDelayed({
                    trailingScan = false
                    lastScanAt = android.os.SystemClock.uptimeMillis()
                    scanInto(root)
                }, SCAN_MIN_INTERVAL_MS - since)
            }
            return
        }
        lastScanAt = now
        scanInto(root)
    }

    private fun scanInto(view: View) {
        val adapter = WebViewAdapterRegistry.adapterFor(view)
        if (adapter != null) {
            ensureBridge(adapter, view)
            return
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) scanInto(view.getChildAt(i))
        }
    }

    private fun ensureBridge(adapter: WebViewEngineAdapter, view: View) {
        if (bridged[view] == true) return
        try {
            if (adapter.installChangeSignal(view) { ViewTreeChangeEmitter.noteChange("webview") }) {
                bridged[view] = true
            }
        } catch (_: Throwable) {
            // 信号只是优化提示，装不上由服务端退回定时轮询。
        }
    }
}
