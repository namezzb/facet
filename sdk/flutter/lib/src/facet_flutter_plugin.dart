import 'package:flutter/widgets.dart';
import 'package:flutter/semantics.dart';
import 'channel_bridge.dart';
import 'inspector_bridge.dart';

class FacetFlutter {
  static SemanticsHandle? _semanticsHandle;
  static bool _initialized = false;

  static void init() {
    if (_initialized) return;
    _initialized = true;
    WidgetsFlutterBinding.ensureInitialized();
    _semanticsHandle = SemanticsBinding.instance.ensureSemantics();
    ChannelBridge.register();
    InspectorBridge.enableRebuildTracking();
    InspectorBridge.setupPubRootDirectories();
  }

  static void dispose() {
    ChannelBridge.unregister();
    _semanticsHandle?.dispose();
    _semanticsHandle = null;
    _initialized = false;
  }
}
