import 'element_identity.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

class InspectorBridge {
  static bool _trackingEnabled = false;
  static final Map<int, int> _rebuildCounts = {};
  static bool _pubRootsSetup = false;

  static bool get isCreationTrackingAvailable {
    if (!kDebugMode) return false;
    try {
      return WidgetInspectorService.instance.isWidgetCreationTracked();
    } catch (_) {
      return false;
    }
  }

  /// Auto-detect project root from the widget tree and configure
  /// WidgetInspectorService pub root directories so that
  /// debugIsWidgetLocalCreation works correctly.
  static void setupPubRootDirectories() {
    if (!kDebugMode || _pubRootsSetup) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _detectAndSetPubRoots();
    });
  }

  static void _detectAndSetPubRoots() {
    if (_pubRootsSetup) return;
    try {
      final rootElement = WidgetsBinding.instance.rootElement;
      if (rootElement == null) return;

      String? projectPath;
      void walker(Element element) {
        if (projectPath != null) return;
        final location = getCreationLocation(element);
        if (location != null) {
          final file = location['file'] as String?;
          if (file != null && !_isFrameworkOrPackagePath(file)) {
            final parsed = Uri.parse(file).path;
            final libIndex = parsed.lastIndexOf('/lib/');
            if (libIndex > 0) {
              projectPath = parsed.substring(0, libIndex + 1);
            }
          }
        }
        if (projectPath == null) {
          element.visitChildren(walker);
        }
      }
      rootElement.visitChildren(walker);

      if (projectPath != null) {
        // The SDK is an inspector client; register its project roots through the
        // same non-virtual API used by Flutter's inspector service extension.
        // ignore: invalid_use_of_protected_member
        WidgetInspectorService.instance.addPubRootDirectories([projectPath!]);
        _pubRootsSetup = true;
      }
    } catch (_) {}
  }

  /// Extracts creation location from an Element by serializing its widget's
  /// DiagnosticsNode using InspectorSerializationDelegate, which has access
  /// to the private _HasCreationLocation interface.
  static Map<String, dynamic>? getCreationLocation(Element element) {
    if (!kDebugMode) return null;
    try {
      final widget = element.widget;
      final node = widget.toDiagnosticsNode();
      final delegate = InspectorSerializationDelegate(
        groupName: 'facet_inspector',
        summaryTree: true,
        service: WidgetInspectorService.instance,
        subtreeDepth: 0,
        includeProperties: false,
      );
      final json = node.toJsonMap(delegate);
      final location = json['creationLocation'];
      if (location is Map<String, Object?>) {
        return {
          if (location['file'] != null) 'file': location['file'],
          if (location['line'] != null) 'line': location['line'],
          if (location['column'] != null) 'column': location['column'],
          if (location['name'] != null) 'name': location['name'],
        };
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static void enableRebuildTracking() {
    if (!kDebugMode || _trackingEnabled) return;
    _trackingEnabled = true;
  }

  static bool get isRebuildTrackingEnabled => _trackingEnabled;

  static int getRebuildCount(Element element) {
    if (!_trackingEnabled) return 0;
    return _rebuildCounts[ElementIdentity.of(element)] ?? 0;
  }

  static void recordRebuild(Element element) {
    if (!_trackingEnabled) return;
    final key = ElementIdentity.of(element);
    _rebuildCounts[key] = (_rebuildCounts[key] ?? 0) + 1;
  }

  static void resetRebuildCounts() {
    _rebuildCounts.clear();
  }

  /// Determines whether this element's widget was created in the user's
  /// project (vs inside the Flutter framework or a third-party package).
  ///
  /// Primary path: Flutter's built-in debugIsWidgetLocalCreation which uses
  /// pub root directories. Falls back to a path-based heuristic when
  /// creation tracking is unavailable or returns a null location.
  static bool isCreatedByLocalProject(Element element) {
    if (!kDebugMode) return true;
    try {
      final result = debugIsWidgetLocalCreation(element.widget);
      return result;
    } catch (_) {
      return true;
    }
  }

  /// Path-based check for whether a creation location file path belongs to the
  /// Flutter framework or a third-party pub package. Used as a fallback and
  /// for filtering in the element collector.
  static bool isFrameworkOrPackagePath(String filePath) {
    return _isFrameworkOrPackagePath(filePath);
  }

  static bool _isFrameworkOrPackagePath(String path) {
    if (path.contains('packages/flutter/')) return true;
    if (path.contains('packages/flutter_localizations/')) return true;
    if (path.contains('packages/flutter_test/')) return true;
    if (path.contains('/.pub-cache/')) return true;
    if (path.contains('/hosted/pub.dev/')) return true;
    if (path.contains('/hosted/pub.dartlang.org/')) return true;
    if (path.contains('/.dart_tool/')) return true;
    return false;
  }
}
