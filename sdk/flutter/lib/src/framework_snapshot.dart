import 'package:flutter/widgets.dart';
import 'element_collector.dart';
import 'render_evidence_collector.dart';

/// Semantic and render facts are read synchronously in the same Dart callback.
class FrameworkSnapshot {
  static Map<String, dynamic> capture() {
    final views = WidgetsBinding.instance.renderViews.toList(growable: false);
    final itemsByView = <int, List<Map<String, dynamic>>>{};
    final owners = <int>{};
    void collectOwners(Map<String, dynamic> item) {
      owners.add(item['oid'] as int);
      for (final child
          in (item['subitems'] as List).cast<Map<String, dynamic>>())
        collectOwners(child);
    }

    for (final view in views) {
      final id = view.flutterView.viewId;
      final items = ElementCollector.collectTree(viewId: id);
      itemsByView[id] = items;
      items.forEach(collectOwners);
    }
    final scenes = RenderEvidenceCollector.capture(ownerOids: owners);
    return {
      'epoch': RenderEvidenceCollector.epoch,
      // Native mobile embedders attach their surface to this explicit engine view.
      // A headless/multi-view embedder with no implicit view must bind a view explicitly.
      'implicitViewId':
          WidgetsBinding.instance.platformDispatcher.implicitView?.viewId,
      'views': scenes
          .map(
            (scene) => {
              'viewId': scene['viewId'],
              'items': itemsByView[scene['viewId']] ?? <Map<String, dynamic>>[],
              'renderScene': scene,
            },
          )
          .toList(),
    };
  }
}
