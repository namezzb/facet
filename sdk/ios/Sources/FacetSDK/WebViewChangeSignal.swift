import Foundation
#if canImport(WebKit)
import WebKit
#endif

/// planning/335 —— WebView 的「界面树变了」信号。
///
/// DOM 变化不走 UIKit 的 `layoutSubviews`，原生布局信号看不见；服务端的自校准会把这台设备判成
/// 「信号瞎了」、退回定时轮询——不变慢，但也省不了帧。这里在页面里挂一个 `MutationObserver`，
/// 经 `WKScriptMessageHandler` 调 `ViewTreeChangeEmitter.noteChange(source: "webview")`，
/// 与布局信号共用原生节流与推送。
///
/// **在哪儿装**：WebView collector 每次 prefetch 发现的 WKWebView 上装一次（没有 WebView 的
/// 生命周期钩子，而 wait 的第一帧必然走 prefetch，所以最晚在第一帧之后生效）。
/// - message handler 按 `WKUserContentController` 去重（同名重复 `add` 会抛 ObjC 异常；
///   多个 WebView 可能共享一个 controller）；
/// - `WKUserScript`（document end）让之后的导航自动重挂；当前文档用 `evaluateJavaScript` 立即挂。
///
/// **页面侧**：首沿 + 100ms 尾沿节流，少过桥；SDK 自己的高亮浮层（`data-facet-highlight`）
/// 引起的变化不算。脚本幂等（`window.__facetDomSignal`）。
public enum WebViewChangeSignal {

    static let handlerName = "facetDomChanged"

    /// 页面里的观察脚本。`post` 是把一次变化交给原生的 JS 表达式。
    /// 与 Android `WebViewChangeSignal.SCRIPT` 同一段逻辑，只有桥不同。
    static func observerScript(post: String) -> String {
        """
        (function(){
          if (window.__facetDomSignal) return;
          var post = function(){ try { \(post); } catch (e) {} };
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
        """
    }

    #if canImport(UIKit) && canImport(WebKit)
    static let script = observerScript(post: "window.webkit.messageHandlers.\(handlerName).postMessage(0)")

    private static let installedControllers = NSHashTable<WKUserContentController>.weakObjects()

    /// 在这个 WebView 上装信号。主线程调用；幂等。
    static func install(on webView: WKWebView) {
        let controller = webView.configuration.userContentController
        if !installedControllers.contains(controller) {
            installedControllers.add(controller)
            // controller 强引用 handler：用不持有任何东西的蹦床，避免循环引用。
            controller.add(Trampoline(), name: handlerName)
            controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private final class Trampoline: NSObject, WKScriptMessageHandler {
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            ViewTreeChangeEmitter.noteChange(source: "webview")
        }
    }
    #endif
}
