import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'element_identity.dart';
import 'render_evidence_collector.dart';

/// Read-only framework hit testing; a hit path is not a Gesture Arena winner.
class HitTestService {
  static Map<String, dynamic>? hitTestAt(double x, double y, {int? viewId}) {
    final binding = WidgetsBinding.instance;
    final views = binding.renderViews.toList(growable: false);
    Map<String, dynamic> unknown(String reason) => {
      'status': 'unknown', 'reason': reason, 'x': x, 'y': y, 'epoch': RenderEvidenceCollector.epoch,
      'viewIds': views.map((view) => view.flutterView.viewId).toList(),
      'entries': <Map<String, dynamic>>[], 'path': <Map<String, dynamic>>[],
      'hitCount': 0,
    };
    if (!x.isFinite || !y.isFinite) return unknown('invalid-point');
    if (views.isEmpty) return unknown('no-render-view');
    if (viewId == null && views.length != 1) return unknown('ambiguous-render-view');
    final matches = viewId == null
        ? views
        : views.where((view) => view.flutterView.viewId == viewId).toList();
    if (matches.length != 1) return unknown('render-view-not-found');
    final renderView = matches.single;
    final result = HitTestResult();
    try {
      binding.hitTestInView(result, Offset(x, y), renderView.flutterView.viewId);
    } catch (_) {
      return unknown('framework-hit-test-failed');
    }

    // Only RenderObjectElement owns a render object. Stateless/Stateful aliases
    // otherwise map to the same object and used to mask its actual owner.
    final owners = Map<RenderObject, Element>.identity();
    var visited = 0;
    void visit(Element element) {
      visited++;
      if (element is RenderObjectElement) owners[element.renderObject] = element;
      element.visitChildren(visit);
    }
    final root = binding.rootElement;
    if (root != null) visit(root);

    final path = <Map<String, dynamic>>[];
    final entries = <Map<String, dynamic>>[];
    for (final hit in result.path) {
      final target = hit.target;
      final owner = target is RenderObject ? owners[target] : null;
      final item = <String, dynamic>{
        'renderType': target.runtimeType.toString(),
        'mapped': owner != null,
        if (owner != null) 'oid': ElementIdentity.of(owner),
        if (owner != null) 'widgetType': owner.widget.runtimeType.toString(),
        if (owner == null) 'reason': target is RenderObject
            ? 'render-owner-unavailable' : 'non-render-hit-target',
        if (target is RenderBox && target.hasSize) 'size': {
          'width': target.size.width, 'height': target.size.height,
        },
      };
      path.add(item);
      if (owner != null) entries.add(item);
    }
    return {
      'status': 'known', 'kind': 'framework-hit-test',
      'epoch': RenderEvidenceCollector.epoch,
      'viewId': renderView.flutterView.viewId,
      'x': x, 'y': y, 'hitCount': entries.length,
      'entries': entries, 'path': path, 'visitedElements': visited,
    };
  }
}
