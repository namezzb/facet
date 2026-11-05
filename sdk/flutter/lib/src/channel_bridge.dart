import 'package:flutter/services.dart';
import 'element_collector.dart';
import 'screenshot_capture.dart';
import 'detail_inspector.dart';
import 'hit_test_service.dart';
import 'highlight_service.dart';
import 'inspector_bridge.dart';
import 'framework_snapshot.dart';
import 'render_evidence_collector.dart';
import 'view_change_signal.dart';

class ChannelBridge {
  static const _channel = MethodChannel('com.facet.flutter');

  static void register() {
    RenderEvidenceCollector.observeFrames();
    _channel.setMethodCallHandler(_handleMethodCall);
    // planning/335 —— 语义树变化 → 原生 SDK 的界面变化信号。
    ViewChangeSignal.install(_channel);
  }

  static void unregister() {
    _channel.setMethodCallHandler(null);
  }

  static Future<dynamic> _handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'collectTree':
        return FrameworkSnapshot.capture();
      case 'screenshot':
        final arguments = _requireArguments(call);
        final oid = arguments['oid'] as int;
        final ratio = (arguments['maxPixelRatio'] as num?)?.toDouble() ?? 2.0;
        return await ScreenshotCapture.capture(oid, maxPixelRatio: ratio);
      case 'detail':
        final arguments = _requireArguments(call);
        final oid = arguments['oid'] as int;
        return DetailInspector.inspect(oid);
      case 'hitTest':
        final arguments = _requireArguments(call);
        final x = (arguments['x'] as num).toDouble();
        final y = (arguments['y'] as num).toDouble();
        return HitTestService.hitTestAt(x, y, viewId: arguments['viewId'] as int?);
      case 'collectSubtree':
        final arguments = _requireArguments(call);
        final oid = arguments['oid'] as int;
        final depth = (arguments['depth'] as int?) ?? ElementCollector.defaultSubtreeMaxDepth;
        final maxNodes = (arguments['maxNodes'] as int?) ?? 200;
        return ElementCollector.collectSubtree(oid,
            maxDepth: depth, maxNodes: maxNodes);
      case 'highlight':
        final arguments = _requireArguments(call);
        final oid = arguments['oid'] as int;
        final durationMs = (arguments['durationMs'] as int?) ?? 1200;
        return HighlightService.highlight(oid, durationMs: durationMs);
      case 'resetRebuildCounts':
        InspectorBridge.resetRebuildCounts();
        return null;
      case 'getInspectorCapabilities':
        return {
          'creationTracking': InspectorBridge.isCreationTrackingAvailable,
          'rebuildTracking': InspectorBridge.isRebuildTrackingEnabled,
        };
      default:
        throw PlatformException(
          code: 'UNSUPPORTED',
          message: 'Unknown method: ${call.method}',
        );
    }
  }

  static Map<dynamic, dynamic> _requireArguments(MethodCall call) {
    final arguments = call.arguments;
    if (arguments is! Map) {
      throw PlatformException(
        code: 'INVALID_ARGUMENTS',
        message: '${call.method} requires map arguments',
      );
    }
    if (arguments['epoch'] != RenderEvidenceCollector.epoch) {
      throw PlatformException(code: 'STALE_ENGINE_EPOCH', message: 'The Flutter engine changed; collect a new snapshot before querying a node.');
    }
    return arguments;
  }
}
