import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

class SemanticsEnricher {
  static Map<String, dynamic> enrich(Element element) {
    final result = <String, dynamic>{};
    final renderObject = element.findRenderObject();
    if (renderObject == null) return result;

    SemanticsNode? semanticsNode;
    try {
      if (renderObject.debugSemantics != null) {
        semanticsNode = renderObject.debugSemantics;
      }
    } catch (_) {}

    if (semanticsNode == null) return result;

    final data = semanticsNode.getSemanticsData();

    if (data.label.isNotEmpty) {
      result['accessibilityLabel'] = data.label;
    }

    if (data.identifier.isNotEmpty) {
      result['accessibilityIdentifier'] = data.identifier;
    }

    if (data.hasAction(SemanticsAction.tap)) {
      result['click'] = true;
    }

    if (data.hasAction(SemanticsAction.longPress)) {
      result['longClick'] = true;
    }

    // ignore: deprecated_member_use
    if (data.hasFlag(SemanticsFlag.hasImplicitScrolling)) {
      result['scrollable'] = true;
    }

    return result;
  }
}
