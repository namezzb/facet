import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoTextField;

class WidgetInputState {
  final bool? focused;
  final bool? focusable;
  final bool? editable;
  final String? value;
  final String? placeholder;

  const WidgetInputState({this.focused, this.focusable, this.editable, this.value, this.placeholder});
}

/// Shared widget capability detection helpers.
///
/// Single source of truth for detecting click, long-click, scroll, text,
/// visibility, and error state. Used by both [NodeScorer] (scoring) and
/// [ElementCollector] (JSON property extraction) to prevent divergence.
class WidgetCapabilities {
  /// Whether the widget has a tap/click handler.
  static bool hasClickHandler(Element element) {
    final widget = element.widget;
    if (widget is GestureDetector && widget.onTap != null) return true;
    if (widget is InkWell && widget.onTap != null) return true;
    if (widget is InkResponse && widget.onTap != null) return true;
    if (widget is IconButton) return true;
    if (widget is ElevatedButton) return true;
    if (widget is TextButton) return true;
    if (widget is OutlinedButton) return true;
    if (widget is FilledButton) return true;
    if (widget is FloatingActionButton) return true;
    return false;
  }

  /// Whether the widget has a long-press handler.
  static bool hasLongClickHandler(Element element) {
    final widget = element.widget;
    if (widget is GestureDetector && widget.onLongPress != null) return true;
    if (widget is InkWell && widget.onLongPress != null) return true;
    if (widget is InkResponse && widget.onLongPress != null) return true;
    return false;
  }

  /// Whether the widget is a scrollable container.
  static bool isScrollable(Widget widget) {
    return widget is ScrollView ||
        widget is ListView ||
        widget is GridView ||
        widget is SingleChildScrollView ||
        widget is CustomScrollView ||
        widget is PageView;
  }

  /// Whether the widget has meaningful text content.
  static bool hasText(Widget widget) {
    if (widget is Text && widget.data != null && widget.data!.isNotEmpty) return true;
    if (widget is RichText) return true;
    if (widget is SelectableText && widget.data != null && widget.data!.isNotEmpty) return true;
    if (widget is EditableText) return true;
    return false;
  }

  /// Whether the widget has a meaningful ValueKey.
  static bool hasMeaningfulValueKey(Widget widget) {
    if (widget.key is ValueKey) {
      final vk = widget.key as ValueKey;
      return vk.value != null && vk.value.toString().isNotEmpty;
    }
    return false;
  }

  /// Whether the widget is visible (not hidden via Visibility/Offstage).
  static bool isVisible(Widget widget) {
    if (widget is Visibility && !widget.visible) return false;
    if (widget is Offstage && widget.offstage) return false;
    return true;
  }

  /// Whether the widget represents an error state.
  static bool hasError(Element element) {
    return element.widget is ErrorWidget;
  }

  /// Whether the widget is disabled (absorbing or ignoring pointer events).
  static bool isDisabled(Element element) {
    final widget = element.widget;
    if (widget is TextField && !(widget.enabled ?? widget.decoration?.enabled ?? true)) return true;
    if (widget is CupertinoTextField && widget.enabled == false) return true;
    if (widget is AbsorbPointer && widget.absorbing) return true;
    if (widget is IgnorePointer && widget.ignoring) return true;
    return false;
  }

  /// Read the live EditableText even when TextField owns its controller/focus node internally.
  static EditableText? _editableText(Element element) {
    final widget = element.widget;
    if (widget is EditableText) return widget;
    if (widget is! TextField && widget is! CupertinoTextField) return null;
    EditableText? found;
    void visit(Element child) {
      if (found != null || child.widget is TextField || child.widget is CupertinoTextField) return;
      if (child.widget is EditableText) {
        found = child.widget as EditableText;
      } else {
        child.visitChildren(visit);
      }
    }
    element.visitChildren(visit);
    return found;
  }

  static FocusNode? _focusNode(Element element) {
    final widget = element.widget;
    if (widget is! Focus) return null;
    if (widget.focusNode != null) return widget.focusNode;
    // Focus's internal node is exposed through its inherited scope, not widget.focusNode.
    // Check the attached context so a surrounding/descendant Focus cannot masquerade as this one.
    FocusNode? found;
    void visit(Element child) {
      if (found != null) return;
      final candidate = Focus.maybeOf(child, scopeOk: true, createDependency: false);
      if (candidate?.context == element) {
        found = candidate;
      } else {
        child.visitChildren(visit);
      }
    }
    element.visitChildren(visit);
    return found;
  }

  static WidgetInputState inputState(Element element) {
    final editable = _editableText(element);
    final node = editable?.focusNode ?? _focusNode(element);
    final widget = element.widget;
    return WidgetInputState(
      focused: node?.hasPrimaryFocus,
      focusable: node?.canRequestFocus,
      editable: editable == null ? null : !editable.readOnly,
      // Match existing text redaction; never export the password through the new value field.
      value: editable == null ? null : editable.obscureText ? '***' : editable.controller.text,
      placeholder: widget is TextField ? widget.decoration?.hintText
          : widget is CupertinoTextField ? widget.placeholder : null,
    );
  }

  /// Get scroll direction string for a scrollable widget.
  static String scrollDirection(Widget widget) {
    if (widget is ScrollView) {
      return widget.scrollDirection == Axis.horizontal ? 'horizontal' : 'vertical';
    }
    if (widget is SingleChildScrollView) {
      return widget.scrollDirection == Axis.horizontal ? 'horizontal' : 'vertical';
    }
    if (widget is PageView) {
      return widget.scrollDirection == Axis.horizontal ? 'horizontal' : 'vertical';
    }
    return 'vertical';
  }
}
