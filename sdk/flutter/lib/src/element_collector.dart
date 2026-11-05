import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'color_utils.dart';
import 'semantics_enricher.dart';
import 'flutter_diagnostics.dart';
import 'inspector_bridge.dart';
import 'node_scorer.dart';
import 'node_signals.dart';
import 'widget_capabilities.dart';
import 'render_visibility.dart';
import 'element_identity.dart';

class ElementCollector {
  // Material focus/input and visibility owners can put button labels beyond
  // 30 retained levels. Keep those facts; the 500-node budget still bounds output.
  static const int _maxDepth = 64;
  static const int _maxNodes = 500;
  // Focus/input and render-evidence owners add meaningful wrapper levels.
  // Use the whole-tree depth budget for subtree capture as well.
  static const int defaultSubtreeMaxDepth = _maxDepth;

  static final NodeScorer _scorer = NodeScorer();

  static List<Map<String, dynamic>> collectTree({int? viewId}) {
    Element? rootElement = WidgetsBinding.instance.rootElement;
    if (rootElement == null) return [];
    if (viewId != null) {
      Element? target;
      void findView(Element element) {
        if (element is RenderObjectElement && element.renderObject is RenderView
            && (element.renderObject as RenderView).flutterView.viewId == viewId) {
          target = element;
          return;
        }
        element.visitChildren(findView);
      }
      findView(rootElement);
      rootElement = target;
      if (rootElement == null) return [];
    }

    final nodeCount = _Counter();
    final items = <Map<String, dynamic>>[];

    rootElement.visitChildren((child) {
      _collectInto(items, child, 0, nodeCount);
    });

    return items;
  }

  static List<Map<String, dynamic>> collectSubtree(int oid,
      {int maxDepth = defaultSubtreeMaxDepth, int maxNodes = 200}) {
    final rootElement = WidgetsBinding.instance.rootElement;
    if (rootElement == null) return [];

    Element? target;
    void finder(Element element) {
      if (target != null) return;
      if (ElementIdentity.matches(element, oid)) {
        target = element;
        return;
      }
      element.visitChildren(finder);
    }

    rootElement.visitChildren(finder);

    if (target == null) return [];

    final nodeCount = _Counter();
    final items = <Map<String, dynamic>>[];

    target!.visitChildren((child) {
      _collectInto(items, child, 0, nodeCount,
          maxDepth: maxDepth,
          maxNodeLimit: maxNodes);
    });

    return items;
  }

  static void _collectInto(
    List<Map<String, dynamic>> out,
    Element element,
    int depth,
    _Counter nodeCount, {
    int maxDepth = _maxDepth,
    int maxNodeLimit = _maxNodes,
  }) {
    if (depth > maxDepth || nodeCount.value >= maxNodeLimit) return;

    // Multi-signal scoring: evaluate whether to keep this node.
    final decision = RenderVisibility.mustKeep(element)
        ? FilterDecision.keep
        : _scorer.evaluate(element);

    switch (decision) {
      case FilterDecision.spliceThrough:
        // Filter this node but promote children to parent (splice-through).
        // This matches Flutter DevTools' _getChildrenFiltered behavior.
        element.visitChildren((child) {
          _collectInto(out, child, depth, nodeCount,
              maxDepth: maxDepth,
              maxNodeLimit: maxNodeLimit);
        });
        return;

      case FilterDecision.filter:
        // Completely remove this leaf node.
        return;

      case FilterDecision.keep:
        // Fall through to build the node.
        break;
    }

    nodeCount.value++;

    final widget = element.widget;
    final className = widget.runtimeType.toString();
    final geometry = _extractGeometry(element);
    final semantics = SemanticsEnricher.enrich(element);
    final diagnostics = FlutterDiagnostics.extract(element);
    final text = _extractTextContent(widget, semantics);
    final capabilities = _extractCapabilities(element, widget);
    final visual = _extractVisualProperties(widget);
    final subitems = _collectChildren(
      element,
      depth,
      nodeCount,
      maxDepth,
      maxNodeLimit,
    );
    final result = _buildResult(
      element: element,
      widget: widget,
      className: className,
      geometry: geometry,
      semantics: semantics,
      text: text,
      capabilities: capabilities,
      visual: visual,
      subitems: subitems,
    );
    _appendDebugMetadata(result, element, widget, diagnostics);

    out.add(result);
  }

  static ({double x, double y, double width, double height}) _extractGeometry(
      Element element) {
    final foundRenderObject = element.findRenderObject();
    final renderBox = foundRenderObject is RenderBox ? foundRenderObject : null;
    if (renderBox == null || !renderBox.hasSize) {
      return (x: 0, y: 0, width: 0, height: 0);
    }

    try {
      final frame = MatrixUtils.transformRect(
        renderBox.getTransformTo(null),
        Offset.zero & renderBox.size,
      );
      if (!frame.isFinite) return (x: 0, y: 0, width: 0, height: 0);
      return (
        x: frame.left,
        y: frame.top,
        width: frame.width,
        height: frame.height,
      );
    } catch (_) {
      return (x: 0, y: 0, width: 0, height: 0);
    }
  }

  static String? _extractTextContent(
    Widget widget,
    Map<String, dynamic> semantics,
  ) {
    String? text;
    if (widget is Text) {
      text = widget.data ?? widget.textSpan?.toPlainText();
    } else if (widget is RichText) {
      text = widget.text.toPlainText();
    } else if (widget is SelectableText) {
      text = widget.data;
    } else if (widget is EditableText) {
      text = widget.obscureText ? '***' : widget.controller.text;
    }
    return text ?? semantics['accessibilityLabel'] as String?;
  }

  static String? _extractKeyValue(Widget widget) {
    if (widget.key is ValueKey) {
      return (widget.key as ValueKey).value?.toString();
    }
    if (widget.key is GlobalKey) {
      return widget.key.toString();
    }
    return null;
  }

  static ({
    bool isClickable,
    bool isLongClickable,
    bool isScrollable,
    bool isDisabled,
    WidgetInputState inputState,
  }) _extractCapabilities(Element element, Widget widget) {
    return (
      isClickable: WidgetCapabilities.hasClickHandler(element),
      isLongClickable: WidgetCapabilities.hasLongClickHandler(element),
      isScrollable: WidgetCapabilities.isScrollable(widget),
      isDisabled: WidgetCapabilities.isDisabled(element),
      inputState: WidgetCapabilities.inputState(element),
    );
  }

  static _VisualProperties _extractVisualProperties(Widget widget) {
    String? backgroundColor;
    double? textSize;
    String? textColor;
    String? textFont;
    int? textWeight;
    int? textMaxLines;
    String? textAlignment;
    double? cornerRadius;
    double? elevation;
    double? borderWidth;
    String? borderColor;

    if (widget is Container && widget.decoration is BoxDecoration) {
      final decoration = widget.decoration as BoxDecoration;
      backgroundColor = colorToHex(decoration.color);
      cornerRadius = _borderRadiusToDouble(decoration.borderRadius);
      if (decoration.border is Border) {
        final border = decoration.border as Border;
        borderWidth = border.top.width > 0 ? border.top.width : null;
        borderColor = colorToHex(border.top.color);
      }
    }
    if (widget is DecoratedBox && widget.decoration is BoxDecoration) {
      final decoration = widget.decoration as BoxDecoration;
      backgroundColor ??= colorToHex(decoration.color);
      cornerRadius ??= _borderRadiusToDouble(decoration.borderRadius);
    }
    if (widget is ColoredBox) {
      backgroundColor ??= colorToHex(widget.color);
    }
    if (widget is Material) {
      backgroundColor ??= colorToHex(widget.color);
      elevation ??= widget.elevation > 0 ? widget.elevation : null;
      cornerRadius ??= _borderRadiusToDouble(widget.borderRadius);
    }
    if (widget is Card) {
      elevation ??= widget.elevation;
      final shape = widget.shape;
      if (shape is RoundedRectangleBorder) {
        cornerRadius ??= _borderRadiusToDouble(shape.borderRadius);
      }
    }

    if (widget is Text && widget.style != null) {
      textSize = widget.style!.fontSize;
      textColor = colorToHex(widget.style!.color);
      textFont = widget.style!.fontFamily;
      textWeight = _fontWeightToInt(widget.style!.fontWeight);
      textMaxLines = widget.maxLines;
      textAlignment = _textAlignToString(widget.textAlign);
    }

    return _VisualProperties(
      backgroundColor: backgroundColor,
      textSize: textSize,
      textColor: textColor,
      textFont: textFont,
      textWeight: textWeight,
      textMaxLines: textMaxLines,
      textAlignment: textAlignment,
      cornerRadius: cornerRadius,
      elevation: elevation,
      borderWidth: borderWidth,
      borderColor: borderColor,
    );
  }

  static List<Map<String, dynamic>> _collectChildren(
    Element element,
    int depth,
    _Counter nodeCount,
    int maxDepth,
    int maxNodeLimit,
  ) {
    final subitems = <Map<String, dynamic>>[];
    element.visitChildren((child) {
      if (nodeCount.value < maxNodeLimit) {
        _collectInto(
          subitems,
          child,
          depth + 1,
          nodeCount,
          maxDepth: maxDepth,
          maxNodeLimit: maxNodeLimit,
        );
      }
    });
    return subitems;
  }

  static Map<String, dynamic> _buildResult({
    required Element element,
    required Widget widget,
    required String className,
    required ({double x, double y, double width, double height}) geometry,
    required Map<String, dynamic> semantics,
    required String? text,
    required ({
      bool isClickable,
      bool isLongClickable,
      bool isScrollable,
      bool isDisabled,
      WidgetInputState inputState,
    }) capabilities,
    required _VisualProperties visual,
    required List<Map<String, dynamic>> subitems,
  }) {
    final result = <String, dynamic>{
      'cls': className,
      'oid': ElementIdentity.of(element),
      'frame': {
        'x': _safeDouble(geometry.x),
        'y': _safeDouble(geometry.y),
        'width': _safeDouble(geometry.width),
        'height': _safeDouble(geometry.height),
      },
      'bounds': {
        'x': 0.0,
        'y': 0.0,
        'width': _safeDouble(geometry.width),
        'height': _safeDouble(geometry.height),
      },
      'alpha': RenderVisibility.alpha(element),
      'isHidden': RenderVisibility.hidden(element),
      'source': 'flutter',
      'virtual': true,
      'subitems': subitems,
    };

    final clipsToBounds = RenderVisibility.clipsToBounds(element);
    if (clipsToBounds != null) result['clipsToBounds'] = clipsToBounds;

    final keyValue = _extractKeyValue(widget);
    if (keyValue != null) result['accessibilityIdentifier'] = keyValue;
    if (semantics['accessibilityLabel'] != null) {
      result['accessibilityLabel'] = semantics['accessibilityLabel'];
    }
    if (text != null) result['text'] = text;
    if (capabilities.isClickable) result['click'] = true;
    if (capabilities.isLongClickable) result['longClick'] = true;
    if (capabilities.isDisabled) result['enabled'] = false;
    final input = capabilities.inputState;
    if (input.focused != null) result['focused'] = input.focused;
    if (input.focusable != null) result['focusable'] = input.focusable;
    if (input.editable != null) result['editable'] = input.editable;
    if (input.value != null) {
      result['value'] = input.value;
      result['text'] = input.value;
    }
    if (input.placeholder != null) result['placeholder'] = input.placeholder;
    if (capabilities.isScrollable) {
      result['scrollable'] = true;
      result['scrollDirection'] = WidgetCapabilities.scrollDirection(widget);
    }
    if (visual.backgroundColor != null) {
      result['backgroundColor'] = visual.backgroundColor;
    }
    if (visual.cornerRadius != null) {
      result['cornerRadius'] = visual.cornerRadius;
    }
    if (visual.textColor != null) result['textColor'] = visual.textColor;
    if (visual.textSize != null) result['textSize'] = visual.textSize;
    if (visual.textFont != null) result['textFont'] = visual.textFont;
    if (visual.textWeight != null) result['textWeight'] = visual.textWeight;
    if (visual.textMaxLines != null) {
      result['textMaxLines'] = visual.textMaxLines;
    }
    if (visual.textAlignment != null) {
      result['textAlignment'] = visual.textAlignment;
    }
    if (visual.elevation != null) result['elevation'] = visual.elevation;
    if (visual.borderWidth != null) result['borderWidth'] = visual.borderWidth;
    if (visual.borderColor != null) result['borderColor'] = visual.borderColor;
    return result;
  }

  static void _appendDebugMetadata(
    Map<String, dynamic> result,
    Element element,
    Widget widget,
    Map<String, dynamic> diagnostics,
  ) {
    final renderObject = element.renderObject;
    if (renderObject is RenderFlex && _checkFlexOverflow(renderObject)) {
      result['hasOverflow'] = true;
    }

    final classChain = _buildClassChain(widget);
    if (classChain.isNotEmpty) result['classChain'] = classChain;
    if (diagnostics.isNotEmpty) result['flutterDebug'] = diagnostics;

    final creationLocation = InspectorBridge.getCreationLocation(element);
    if (creationLocation != null) result['creationLocation'] = creationLocation;

    // Primary: use debugIsWidgetLocalCreation. Secondary: validate against
    // the actual creationLocation file path for robustness.
    bool isLocal = InspectorBridge.isCreatedByLocalProject(element);
    if (isLocal && creationLocation != null) {
      final file = creationLocation['file'] as String?;
      if (file != null && InspectorBridge.isFrameworkOrPackagePath(file)) {
        isLocal = false;
      }
    }
    result['isLocalProject'] = isLocal;
  }

  static double _safeDouble(double value) => value.isFinite ? value : 0.0;

  // --- Collector-specific helpers ---

  static bool _checkFlexOverflow(RenderFlex flex) {
    try {
      final desc = flex.toStringShort();
      return desc.contains('OVERFLOWING');
    } catch (_) {
      return false;
    }
  }

  // --- Visual property helpers ---

  static double? _borderRadiusToDouble(dynamic br) {
    if (br is BorderRadius) {
      return br.topLeft.x;
    }
    return null;
  }

  static int? _fontWeightToInt(FontWeight? fw) {
    return fw?.value;
  }

  static String? _textAlignToString(TextAlign? align) {
    if (align == null) return null;
    switch (align) {
      case TextAlign.left:
        return 'left';
      case TextAlign.right:
        return 'right';
      case TextAlign.center:
        return 'center';
      case TextAlign.justify:
        return 'justify';
      case TextAlign.start:
        return 'start';
      case TextAlign.end:
        return 'end';
    }
  }

  static List<String> _buildClassChain(Widget widget) {
    final chain = <String>[widget.runtimeType.toString()];

    void append(String className) {
      if (chain.last != className) chain.add(className);
    }

    if (widget is ParentDataWidget) {
      append('ParentDataWidget');
      append('ProxyWidget');
    } else if (widget is InheritedWidget) {
      append('InheritedWidget');
      append('ProxyWidget');
    } else if (widget is ProxyWidget) {
      append('ProxyWidget');
    } else if (widget is LeafRenderObjectWidget) {
      append('LeafRenderObjectWidget');
      append('RenderObjectWidget');
    } else if (widget is SingleChildRenderObjectWidget) {
      append('SingleChildRenderObjectWidget');
      append('RenderObjectWidget');
    } else if (widget is MultiChildRenderObjectWidget) {
      append('MultiChildRenderObjectWidget');
      append('RenderObjectWidget');
    } else if (widget is StatefulWidget) {
      append('StatefulWidget');
    } else if (widget is StatelessWidget) {
      append('StatelessWidget');
    }

    append('Widget');
    return chain;
  }
}

class _VisualProperties {
  const _VisualProperties({
    this.backgroundColor,
    this.textSize,
    this.textColor,
    this.textFont,
    this.textWeight,
    this.textMaxLines,
    this.textAlignment,
    this.cornerRadius,
    this.elevation,
    this.borderWidth,
    this.borderColor,
  });

  final String? backgroundColor;
  final double? textSize;
  final String? textColor;
  final String? textFont;
  final int? textWeight;
  final int? textMaxLines;
  final String? textAlignment;
  final double? cornerRadius;
  final double? elevation;
  final double? borderWidth;
  final String? borderColor;
}

class _Counter {
  int value = 0;
}
