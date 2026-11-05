import 'package:flutter/material.dart';
import 'node_signals.dart';
import 'widget_role.dart';
import 'widget_capabilities.dart';
import 'inspector_bridge.dart';

/// Multi-signal scoring engine for Flutter widget tree filtering.
///
/// Replaces the previous hardcoded `_transparentTypes` / `_preservedTypes`
/// black/whitelist approach with a weighted scoring system.
///
/// Signals (in priority order):
/// 1. Creation location — is the widget created in the user's project?
/// 2. Widget role — type hierarchy classification
/// 3. RenderObject metadata — has size, is repaint boundary
/// 4. Semantics — has accessibility label
/// 5. Interaction overrides — click, text, ValueKey, scroll
/// 6. Error state — ErrorWidget always shown
///
/// See: planning/87-flutter-node-filter-optimization.md §4.2
class NodeScorer {
  /// Scoring weights — can be tuned via configuration.
  static const int weightCreationLocation = 100;
  static const int weightWidgetRole = 50;
  static const int weightRenderObject = 30;
  static const int weightSemantics = 20;

  /// Decision thresholds.
  static const int keepThreshold = 50;
  static const int forceKeepScore = 100;
  static const int errorForceKeepScore = 200;

  /// Evaluate whether an element should be kept in the summary tree.
  FilterDecision evaluate(Element element) {
    final signals = collectSignals(element);
    final score = calculateScore(signals);
    return makeDecision(score, signals);
  }

  /// Collect all signal dimensions for an element.
  NodeSignals collectSignals(Element element) {
    final widget = element.widget;
    final widgetRole = classifyWidgetRole(widget);
    final renderObject = element.findRenderObject();
    final renderBox = renderObject is RenderBox ? renderObject : null;
    final hasSize = renderBox?.hasSize ?? false;

    // ParentDataWidgets (LayoutId, Expanded, Positioned, Flexible) don't own
    // their RenderObject — findRenderObject() returns a descendant's RO.
    // Don't credit them for the descendant's size/repaintBoundary status.
    final ownsRenderObject = widgetRole != WidgetRole.parentData &&
        widgetRole != WidgetRole.proxyWrapper &&
        widgetRole != WidgetRole.inheritedScope;

    // Check for children without visiting them (avoids side effects).
    bool hasChildren = false;
    try {
      element.visitChildren((_) {
        hasChildren = true;
      });
    } catch (_) {
      hasChildren = false;
    }

    return NodeSignals(
      // Signal #1: Creation Location
      isLocalProject: InspectorBridge.isCreatedByLocalProject(element),

      // Signal #2: Widget Role
      widgetRole: widgetRole,

      // Signal #3: RenderObject metadata
      // Only credit when the element owns the RO (not inherited from child).
      hasRenderObject: ownsRenderObject && renderObject != null,
      isRepaintBoundary: ownsRenderObject && (renderObject?.isRepaintBoundary ?? false),
      hasSize: ownsRenderObject && hasSize,
      size: ownsRenderObject && hasSize ? renderBox?.size : null,

      // Signal #4: Semantics
      hasSemantics: renderObject?.debugSemantics != null,
      semanticsLabel: _extractSemanticsLabel(renderObject),

      // Signal #5: Interaction overrides (shared with ElementCollector)
      hasClickHandler: WidgetCapabilities.hasClickHandler(element),
      hasLongClickHandler: WidgetCapabilities.hasLongClickHandler(element),
      hasText: WidgetCapabilities.hasText(widget),
      hasValueKey: WidgetCapabilities.hasMeaningfulValueKey(widget),
      hasFocusState: WidgetCapabilities.inputState(element).focused != null,
      isScrollable: WidgetCapabilities.isScrollable(widget),

      // Signal #6: Error state
      hasError: WidgetCapabilities.hasError(element),

      // Context
      hasChildren: hasChildren,
      isVisible: WidgetCapabilities.isVisible(widget),
    );
  }

  /// Calculate the total score from collected signals.
  int calculateScore(NodeSignals signals) {
    int score = 0;

    // Signal #1: Creation Location (primary, weight 100)
    // Local project widgets get a large boost; framework widgets get penalized.
    score += signals.isLocalProject ? weightCreationLocation : -(weightCreationLocation ~/ 2);

    // Signal #2: Widget Role (weight 50)
    score += _widgetRoleScore(signals.widgetRole);

    // Signal #3: RenderObject metadata (weight 30)
    if (signals.isRepaintBoundary) score += weightRenderObject;
    if (signals.hasSize && signals.size != null) {
      final s = signals.size!;
      if (s.width > 0 && s.height > 0) {
        score += weightRenderObject;
      } else if (s.width == 0 && s.height == 0) {
        score -= weightRenderObject;
      }
    }

    // Signal #4: Semantics (weight 20)
    if (signals.hasSemantics && signals.semanticsLabel != null && signals.semanticsLabel!.isNotEmpty) {
      score += weightSemantics;
    }

    // Signal #5: Override signals — cap score at forceKeepScore
    if (signals.hasClickHandler ||
        signals.hasLongClickHandler ||
        signals.hasText ||
        signals.hasValueKey ||
        signals.hasFocusState ||
        signals.isScrollable) {
      if (score < forceKeepScore) score = forceKeepScore;
    }

    // Signal #6: Error override — cap score at errorForceKeepScore
    if (signals.hasError) {
      if (score < errorForceKeepScore) score = errorForceKeepScore;
    }

    return score;
  }

  /// Make a filter decision based on score and signals.
  FilterDecision makeDecision(int score, NodeSignals signals) {
    // Invisible widgets with zero size: filter entirely.
    if (!signals.isVisible && signals.hasSize && signals.size != null) {
      final s = signals.size!;
      if (s.width <= 0 && s.height <= 0) {
        return signals.hasChildren ? FilterDecision.spliceThrough : FilterDecision.filter;
      }
    }

    if (score >= keepThreshold) return FilterDecision.keep;

    return signals.hasChildren
        ? FilterDecision.spliceThrough
        : FilterDecision.filter;
  }

  // --- Private helpers ---

  static int _widgetRoleScore(WidgetRole role) {
    switch (role) {
      case WidgetRole.leafRender:
        return 50;
      case WidgetRole.multiChildRender:
        return 40;
      case WidgetRole.singleChildRender:
        return 20;
      case WidgetRole.statelessLeaf:
        return 30;
      case WidgetRole.statefulLeaf:
        return 30;
      case WidgetRole.inheritedScope:
        return -30;
      case WidgetRole.proxyWrapper:
        return -20;
      case WidgetRole.parentData:
        return -10;
      case WidgetRole.other:
        return 0;
    }
  }

  static String? _extractSemanticsLabel(RenderObject? ro) {
    try {
      final semantics = ro?.debugSemantics;
      if (semantics != null) {
        final data = semantics.getSemanticsData();
        final label = data.label;
        if (label.isNotEmpty) return label;
      }
    } catch (_) {}
    return null;
  }
}
