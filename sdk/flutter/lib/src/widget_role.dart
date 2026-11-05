import 'package:flutter/widgets.dart';

/// Classification of a widget's role based on its type hierarchy.
///
/// Replaces string-based type matching with type-safe `is` checks.
/// This aligns with Flutter's own widget hierarchy in `framework.dart`.
enum WidgetRole {
  /// Leaf render widget (e.g. Text, Image, RawImage).
  /// These are visual endpoints in the widget tree.
  leafRender,

  /// Multi-child render widget (e.g. Flex/Row/Column, Stack).
  multiChildRender,

  /// Single-child render widget (e.g. Padding, Center, Align).
  singleChildRender,

  /// InheritedWidget scope (e.g. Theme, MediaQuery, Provider).
  /// Propagates data down the tree; typically framework plumbing.
  inheritedScope,

  /// ParentDataWidget (e.g. Expanded, Positioned, Flexible).
  /// Provides layout hints to parent RenderObject.
  parentData,

  /// Other ProxyWidget (e.g. KeyedSubtree, InheritedTheme).
  proxyWrapper,

  /// StatelessWidget — user-defined leaf.
  statelessLeaf,

  /// StatefulWidget — user-defined stateful component.
  statefulLeaf,

  /// Unknown or unclassified widget.
  other,
}

/// Classifies a widget's role using type hierarchy checks.
///
/// Order matters: more specific types are checked first.
/// For example, `InheritedWidget` is checked before `ProxyWidget`
/// because `InheritedTheme` extends both.
WidgetRole classifyWidgetRole(Widget widget) {
  // InheritedWidget: Theme, MediaQuery, Provider, etc.
  if (widget is InheritedWidget) return WidgetRole.inheritedScope;

  // ParentDataWidget: Expanded, Positioned, Flexible, etc.
  if (widget is ParentDataWidget) return WidgetRole.parentData;

  // Other ProxyWidget: KeyedSubtree, etc.
  if (widget is ProxyWidget) return WidgetRole.proxyWrapper;

  // Render object widgets — these create actual RenderObjects.
  if (widget is LeafRenderObjectWidget) return WidgetRole.leafRender;
  if (widget is MultiChildRenderObjectWidget) return WidgetRole.multiChildRender;
  if (widget is SingleChildRenderObjectWidget) return WidgetRole.singleChildRender;

  // User-defined widgets.
  if (widget is StatelessWidget) return WidgetRole.statelessLeaf;
  if (widget is StatefulWidget) return WidgetRole.statefulLeaf;

  return WidgetRole.other;
}
