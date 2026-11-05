import 'package:flutter/rendering.dart';
import 'widget_role.dart';

/// Collected signals for a single element, used by [NodeScorer] to decide
/// whether to keep, splice-through, or filter a node.
///
/// Each field corresponds to a signal dimension in the multi-signal scoring
/// engine described in planning/87-flutter-node-filter-optimization.md.
class NodeSignals {
  // Signal #1: Creation Location (primary signal, weight 100)
  final bool isLocalProject;

  // Signal #2: Widget role (primary signal, weight 50)
  final WidgetRole widgetRole;

  // Signal #3: RenderObject metadata (auxiliary signal, weight 30)
  final bool hasRenderObject;
  final bool isRepaintBoundary;
  final bool hasSize;
  final Size? size;

  // Signal #4: Semantics (auxiliary signal, weight 20)
  final bool hasSemantics;
  final String? semanticsLabel;

  // Signal #5: Interaction override signals
  final bool hasClickHandler;
  final bool hasLongClickHandler;
  final bool hasText;
  final bool hasValueKey;
  final bool hasFocusState;
  final bool isScrollable;

  // Signal #6: Error state override
  final bool hasError;

  // Context signals
  final bool hasChildren;
  final bool isVisible;

  const NodeSignals({
    required this.isLocalProject,
    required this.widgetRole,
    required this.hasRenderObject,
    required this.isRepaintBoundary,
    required this.hasSize,
    this.size,
    required this.hasSemantics,
    this.semanticsLabel,
    required this.hasClickHandler,
    required this.hasLongClickHandler,
    required this.hasText,
    required this.hasValueKey,
    this.hasFocusState = false,
    required this.isScrollable,
    required this.hasError,
    required this.hasChildren,
    required this.isVisible,
  });
}

/// The filter decision for a single element.
enum FilterDecision {
  /// Keep the node in the output tree.
  keep,

  /// Filter this node but promote (splice) its children to the parent.
  /// This preserves tree connectivity — if `Theme` is filtered, its child
  /// `Scaffold` becomes a direct child of `Theme`'s parent.
  spliceThrough,

  /// Completely remove this node (only when it has no children).
  filter,
}
