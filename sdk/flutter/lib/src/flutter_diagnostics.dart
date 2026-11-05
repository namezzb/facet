import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

class FlutterDiagnostics {
  static Map<String, dynamic> extract(Element element) {
    final result = <String, dynamic>{};
    final widget = element.widget;
    final renderObject = element.findRenderObject();

    result['widgetType'] = widget.runtimeType.toString();

    if (widget.key != null) {
      result['hasKey'] = true;
      result['keyType'] = widget.key.runtimeType.toString();
      if (widget.key is ValueKey) {
        result['widgetKey'] = (widget.key as ValueKey).value?.toString();
      }
    }

    if (renderObject != null) {
      result['renderObjectType'] = renderObject.runtimeType.toString();
    }

    if (renderObject is RenderBox && renderObject.hasSize) {
      try {
        final constraints = renderObject.constraints;
        result['constraints'] = constraints.toString();
        result['constraintsTight'] = constraints.isTight;
        result['constraintsUnbounded'] =
            constraints.maxWidth == double.infinity ||
            constraints.maxHeight == double.infinity;
      } catch (_) {}
    }

    if (renderObject is RenderFlex) {
      try {
        final desc = renderObject.toStringShort();
        if (desc.contains('OVERFLOWING')) {
          result['hasOverflow'] = true;
        }
      } catch (_) {}
    }

    if (renderObject is RenderRepaintBoundary) {
      result['isRepaintBoundary'] = true;
    }

    if (renderObject is RenderFlex) {
      _extractFlexInfo(element, result);
    }

    return result;
  }

  static void _extractFlexInfo(Element element, Map<String, dynamic> result) {
    final flexChildren = <Map<String, dynamic>>[];
    element.visitChildren((child) {
      final widget = child.widget;
      if (widget is Flexible) {
        flexChildren.add({
          'flexFactor': widget.flex,
          'flexFit': widget.fit == FlexFit.tight ? 'tight' : 'loose',
        });
      }
    });
    if (flexChildren.isNotEmpty) {
      result['flexChildren'] = flexChildren;
    }
  }
}
