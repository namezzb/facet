import 'dart:convert';
import 'dart:math';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'render_paint_facts.dart';
import 'element_identity.dart';
import 'render_visibility.dart';

/// Independent render graph: semantic scorer truncation never deletes a painter.
/// Paint templates are interned; primitives are not exposed as fake View refs.
class RenderEvidenceCollector {
  static final _ids = Expando<int>('facet-render-id');
  static int _nextId = 0, _generation = 0;
  static final _epoch =
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${Random.secure().nextInt(0x7fffffff).toRadixString(36)}';
  static final _observing = Expando<bool>('facet-frame-observer');
  static final _frameTimes = Expando<Duration>('facet-frame-time');
  static final _frameSequences = Expando<int>('facet-frame-sequence');
  static String get epoch => _epoch;

  /// Observe natural frames only; never schedule layout/paint to make a capture.
  static void observeFrames() {
    final binding = SchedulerBinding.instance;
    if (_observing[binding] == true) return;
    _observing[binding] = true;
    binding.addPersistentFrameCallback((timestamp) {
      _frameTimes[binding] = timestamp;
      _frameSequences[binding] = (_frameSequences[binding] ?? 0) + 1;
    });
  }

  static List<Map<String, dynamic>> capture({
    Set<int>? ownerOids,
    int maxNodes = 4096,
    int maxDepth = 128,
  }) {
    final binding = WidgetsBinding.instance;
    observeFrames();
    final owners = Map<RenderObject, List<int>>.identity();
    final renderElements = Map<RenderObject, Element>.identity();
    void visit(Element element) {
      if (element is RenderObjectElement)
        renderElements[element.renderObject] = element;
      final oid = ElementIdentity.of(element);
      if (ownerOids == null || ownerOids.contains(oid)) {
        // Multi-view structural elements may not have one unique render object.
        try {
          final render = element.findRenderObject();
          if (render != null) (owners[render] ??= []).add(oid);
        } catch (_) {
          /* No unique owner mapping for this semantic wrapper. */
        }
      }
      element.visitChildren(visit);
    }

    final rootElement = binding.rootElement;
    if (rootElement != null) visit(rootElement);
    final generation = ++_generation;
    return binding.renderViews.map((view) {
      final nodes = <Map<String, dynamic>>[],
          templates = <Map<String, dynamic>>[],
          templateIds = <String, int>{};
      var truncated = false;
      final pipelines = <PipelineOwner>{};
      int identity(RenderObject render) => _ids[render] ??= ++_nextId;
      int? collect(
        RenderObject render,
        int depth, {
        bool parentHidden = false,
      }) {
        if (nodes.length >= maxNodes || depth > maxDepth) {
          truncated = true;
          return null;
        }
        final id = identity(render), children = <RenderObject>[];
        if (render.owner != null) pipelines.add(render.owner!);
        render.visitChildren(children.add);
        final childIds = <int>[];
        final row = <String, dynamic>{
          'id': id,
          'renderType': render.runtimeType.toString(),
          'ownerOids': owners[render] ?? <int>[],
          'children': childIds,
        };
        nodes.add(row);
        final paint = RenderPaintFacts.collect(
          render,
          renderElements[render],
          children.length,
        );
        var hidden = parentHidden;
        var opacity = 1.0;
        if (render.runtimeType == RenderOpacity)
          opacity = (render as RenderOpacity).opacity;
        if (render.runtimeType == RenderSliverOpacity)
          opacity = (render as RenderSliverOpacity).opacity;
        final paintedOpacity = RenderVisibility.paintedAlpha(render);
        if (paintedOpacity != null) opacity = paintedOpacity;
        if (render.runtimeType == RenderOffstage)
          hidden = hidden || (render as RenderOffstage).offstage;
        if (render.runtimeType == RenderSliverOffstage)
          hidden = hidden || (render as RenderSliverOffstage).offstage;
        if (render is RenderSliver &&
            paint['compositing']['state'] == 'known' &&
            render.geometry?.visible == false)
          hidden = true;
        row['opacity'] = opacity;
        row['hidden'] = hidden;
        try {
          // A non-null RenderView target includes its physical-pixel root
          // transform. Null maps to the pipeline root's logical coordinates.
          if (!identical(render.owner?.rootNode, view))
            throw StateError('render-view-owner-mismatch');
          final matrix = render.getTransformTo(null);
          final v = matrix.storage;
          final affine =
              v.every((x) => x.isFinite) &&
              v[2] == 0 &&
              v[3] == 0 &&
              v[6] == 0 &&
              v[7] == 0 &&
              v[8] == 0 &&
              v[9] == 0 &&
              v[10] == 1 &&
              v[11] == 0 &&
              v[14] == 0 &&
              v[15] == 1 &&
              v[0] * v[5] - v[1] * v[4] != 0;
          row['localToRoot'] = affine
              ? RenderPaintFacts.known([v[0], v[1], v[4], v[5], v[12], v[13]])
              : RenderPaintFacts.unknown('non-affine-render-transform');
          final local = render is RenderBox && render.hasSize
              ? Offset.zero & render.size
              : render is RenderView
              ? Offset.zero & render.size
              : render.paintBounds;
          final frame = MatrixUtils.transformRect(matrix, local);
          if (frame.isFinite)
            row['frame'] = RenderPaintFacts.rect(frame);
          else
            row['localToRoot'] = RenderPaintFacts.unknown(
              'nonfinite-render-geometry',
            );
        } catch (_) {
          row['localToRoot'] = RenderPaintFacts.unknown(
            'render-geometry-unavailable',
          );
        }
        for (var i = 0; i < children.length; i++) {
          final childId = collect(
            children[i],
            depth + 1,
            parentHidden:
                render.runtimeType == RenderIndexedStack &&
                (render as RenderIndexedStack).index != i,
          );
          if (childId != null) childIds.add(childId);
        }
        if ([
              RenderOpacity,
              RenderAnimatedOpacity,
              RenderSliverOpacity,
              RenderSliverAnimatedOpacity,
            ].contains(render.runtimeType) &&
            paintedOpacity == null)
          paint['compositing'] = RenderPaintFacts.unknown(
            'opacity-layer-unobserved',
          );
        final key = jsonEncode(paint);
        row['paint'] = templateIds.putIfAbsent(key, () {
          templates.add(paint);
          return templates.length - 1;
        });
        return id;
      }

      final rootId = collect(view, 0);
      final phase = SchedulerBinding.instance.schedulerPhase;
      // Hidden/culled objects can keep debugNeedsPaint forever. Read the actual
      // pipeline work queues instead; these nonVirtual getters never flush work.
      final pending = pipelines.any((pipeline) {
        // ignore: invalid_use_of_protected_member
        final layoutPending = pipeline.nodesNeedingLayout.isNotEmpty;
        // ignore: invalid_use_of_protected_member
        final paintPending = pipeline.nodesNeedingPaint.isNotEmpty;
        return layoutPending || paintPending;
      });
      return <String, dynamic>{
        'collector': 'flutter-render',
        'epoch': _epoch,
        'generation': generation,
        'viewId': view.flutterView.viewId,
        'devicePixelRatio': view.flutterView.devicePixelRatio,
        'viewport': RenderPaintFacts.rect(Offset.zero & view.size),
        'rootId': rootId,
        'nodes': nodes,
        'paintTemplates': templates,
        'truncated': truncated,
        'framePhase': phase.name,
        'pendingRenderWork': pending,
        'hasScheduledFrame': SchedulerBinding.instance.hasScheduledFrame,
        'frameTimeMicros': _frameTimes[binding]?.inMicroseconds,
        'frameSequence': _frameSequences[binding],
      };
    }).toList();
  }
}
