package com.facet.flutter

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import com.facet.sdk.CollectorRegistry
import com.facet.sdk.ViewTreeChangeEmitter

class FacetFlutterPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var collector: FlutterViewTreeCollector? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val ch = MethodChannel(binding.binaryMessenger, "com.facet.flutter")
        channel = ch
        ch.setMethodCallHandler(this)
        val c = FlutterViewTreeCollector(ch, binding.flutterEngine.renderer)
        collector = c
        CollectorRegistry.register(c)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        collector?.let { CollectorRegistry.unregister(it); it.dispose() }
        collector = null
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // planning/335 —— Dart 侧语义树更新了。Flutter 画在自己的 Surface 上，宿主 View 的
            // 布局回调看不见它的变化；由这里接进原生 SDK 的界面变化信号（同一套节流、同一条推送）。
            "viewTreeChanged" -> {
                ViewTreeChangeEmitter.noteChange("flutter")
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}
