import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// planning/335 —— Flutter 侧的「界面树变了」信号。
///
/// Flutter 画在自己的 Surface / 图层上，宿主原生视图的布局回调（Android `OnGlobalLayoutListener`、
/// iOS `layoutSubviews`）看不见它的变化。服务端 wait 若照样信任原生信号，Flutter 页上的等待会从
/// 300ms 轮询退化成 1s 兜底（服务端的自校准会兜住，但那只是不变慢，谈不上省）。
///
/// **听语义树，不听渲染帧**：wait 求值用的就是语义树；渲染帧回调在动画、加载圈这类纯重绘时每帧都会来，
/// 服务端会被叫成 100ms 一帧，比原来的轮询还密。`SemanticsOwner` 是 `ChangeNotifier`，只在有语义节点
/// 真正变化、发出更新时通知。
///
/// 语义树由插件初始化时的 `ensureSemantics()` 常开；owner 可能在第一帧之后才出现、多视图下还会增加，
/// 所以在每帧回调里把新出现的 owner 挂上监听（通常只有一个视图，开销可以忽略）。
///
/// 节流与原生同口径：首沿立即发，100ms 内的后续变化合并成一条尾沿。原生侧还会再节流一次，
/// 这里先压一层是为了少过 MethodChannel。
class ViewChangeSignal {
  static const throttle = Duration(milliseconds: 100);

  static MethodChannel? _channel;
  static final Expando<bool> _attached = Expando<bool>('facet-view-change');
  static DateTime? _lastSent;
  static Timer? _trailing;

  /// 测试用：替换发送动作与时钟。
  static void Function() sendOverride = _defaultSend;
  static DateTime Function() now = DateTime.now;

  static void install(MethodChannel channel) {
    if (_channel != null) return;
    _channel = channel;
    SchedulerBinding.instance.addPersistentFrameCallback((_) => _attachOwners());
    _attachOwners();
  }

  static void _attachOwners() {
    for (final view in RendererBinding.instance.renderViews) {
      final owner = view.owner?.semanticsOwner;
      if (owner == null || _attached[owner] == true) continue;
      _attached[owner] = true;
      owner.addListener(onSemanticsUpdate);
    }
  }

  /// 语义树更新回调。首沿 + 尾沿节流。
  static void onSemanticsUpdate() {
    if (_trailing != null) return;
    final t = now();
    final last = _lastSent;
    if (last == null || t.difference(last) >= throttle) {
      _lastSent = t;
      sendOverride();
      return;
    }
    _trailing = Timer(throttle - t.difference(last), () {
      _trailing = null;
      _lastSent = now();
      sendOverride();
    });
  }

  static void _defaultSend() {
    // 原生侧没接这个方法（老版本插件原生桥）时会回 MissingPluginException，吞掉即可：
    // 信号只是优化提示，缺了由服务端退回定时轮询。
    _channel?.invokeMethod<void>('viewTreeChanged').catchError((_) {});
  }

  /// 测试用：清空状态。
  static void resetForTest() {
    _trailing?.cancel();
    _trailing = null;
    _lastSent = null;
    sendOverride = _defaultSend;
    now = DateTime.now;
  }
}
