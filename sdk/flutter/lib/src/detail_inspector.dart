import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'color_utils.dart';
import 'element_finder.dart';

class DetailInspector {
  static Map<String, dynamic>? inspect(int oid) {
    final element = findElementByOid(oid);
    if (element == null) return null;

    final result = <String, dynamic>{};
    final widget = element.widget;
    final renderObject = element.renderObject;

    result['widgetType'] = widget.runtimeType.toString();

    _extractWidgetProperties(widget, result);

    if (renderObject != null) {
      _extractRenderObjectProperties(renderObject, result);
    }

    if (kDebugMode) {
      _extractDiagnostics(element, result);
    }

    return result;
  }

  static void _extractWidgetProperties(
    Widget widget,
    Map<String, dynamic> result,
  ) {
    if (widget.key != null) {
      result['key'] = widget.key.toString();
    }

    if (widget is Text) {
      result['text'] = widget.data;
      if (widget.style != null) {
        final style = widget.style!;
        result['textStyle'] = <String, dynamic>{
          if (style.fontSize != null) 'fontSize': style.fontSize,
          if (style.fontWeight != null)
            'fontWeight': style.fontWeight.toString(),
          if (style.color != null) 'color': colorToHex(style.color!),
          if (style.fontFamily != null) 'fontFamily': style.fontFamily,
          if (style.letterSpacing != null) 'letterSpacing': style.letterSpacing,
          if (style.height != null) 'lineHeight': style.height,
        };
      }
      if (widget.maxLines != null) result['maxLines'] = widget.maxLines;
      if (widget.textAlign != null)
        result['textAlign'] = widget.textAlign.toString();
      if (widget.overflow != null)
        result['overflow'] = widget.overflow.toString();
    }

    if (widget is Container) {
      if (widget.padding != null) result['padding'] = widget.padding.toString();
      if (widget.margin != null) result['margin'] = widget.margin.toString();
      if (widget.decoration != null) {
        _extractDecoration(widget.decoration!, result);
      }
    }

    if (widget is Image) {
      result['imageWidth'] = widget.width;
      result['imageHeight'] = widget.height;
      result['fit'] = widget.fit?.toString();
    }

    if (widget is Padding) {
      result['padding'] = widget.padding.toString();
    }

    if (widget is SizedBox) {
      result['width'] = widget.width;
      result['height'] = widget.height;
    }

    if (widget is Opacity) {
      result['opacity'] = widget.opacity;
    }
  }

  static void _extractDecoration(
    Decoration decoration,
    Map<String, dynamic> result,
  ) {
    if (decoration is BoxDecoration) {
      if (decoration.color != null) {
        result['decorationColor'] = colorToHex(decoration.color!);
      }
      if (decoration.borderRadius != null) {
        result['borderRadius'] = decoration.borderRadius.toString();
      }
      if (decoration.border != null) {
        result['border'] = decoration.border.toString();
      }
      if (decoration.boxShadow != null && decoration.boxShadow!.isNotEmpty) {
        result['hasShadow'] = true;
      }
    }
  }

  static void _extractRenderObjectProperties(
    RenderObject renderObject,
    Map<String, dynamic> result,
  ) {
    result['renderObjectType'] = renderObject.runtimeType.toString();

    if (renderObject is RenderBox && renderObject.hasSize) {
      final size = renderObject.size;
      result['size'] = {'width': size.width, 'height': size.height};
      final frame = MatrixUtils.transformRect(renderObject.getTransformTo(null), Offset.zero & size);
      if (frame.isFinite) result['frame'] = {
        'x': frame.left, 'y': frame.top, 'width': frame.width, 'height': frame.height,
      };
      result['constraints'] = renderObject.constraints.toString();
    }

    if (renderObject is RenderFlex) {
      result['direction'] = renderObject.direction.toString();
      result['mainAxisAlignment'] = renderObject.mainAxisAlignment.toString();
      result['crossAxisAlignment'] = renderObject.crossAxisAlignment.toString();
      result['mainAxisSize'] = renderObject.mainAxisSize.toString();
    }

    if (renderObject is RenderDecoratedBox) {
      _extractDecoration(renderObject.decoration, result);
    }
  }

  static void _extractDiagnostics(
    Element element,
    Map<String, dynamic> result,
  ) {
    try {
      final node = element.toDiagnosticsNode();
      final properties = node.getProperties();
      final diagMap = <String, String>{};
      for (final prop in properties) {
        if (prop.value != null) {
          diagMap[prop.name ?? prop.runtimeType.toString()] =
              prop.toStringDeep().trim();
        }
      }
      if (diagMap.isNotEmpty) {
        result['diagnostics'] = diagMap;
      }
    } catch (_) {}
  }
}
