import Flutter
import UIKit
import FacetSDK

public class FacetFlutterPlugin: NSObject, FlutterPlugin {
    private var channel: FlutterMethodChannel?
    private var collector: FlutterViewTreeCollector?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let ch = FlutterMethodChannel(
            name: "com.facet.flutter",
            binaryMessenger: registrar.messenger()
        )
        let instance = FacetFlutterPlugin()
        instance.channel = ch
        registrar.addMethodCallDelegate(instance, channel: ch)

        let c = FlutterViewTreeCollector(channel: ch, hostView: { [weak registrar] in registrar?.viewController?.viewIfLoaded })
        instance.collector = c
        CollectorRegistry.shared.register(c)
    }

    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        if let c = collector {
            CollectorRegistry.shared.unregister(c)
            c.dispose()
            collector = nil
        }
        channel = nil
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "viewTreeChanged":
            // planning/335 —— Dart 侧语义树更新了。Flutter 画在自己的图层里，UIKit 的
            // layoutSubviews 看不见它的变化；由这里接进原生 SDK 的界面变化信号。
            ViewTreeChangeEmitter.noteChange(source: "flutter")
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }
}
