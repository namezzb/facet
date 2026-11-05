import 'element_identity.dart';
import 'package:flutter/widgets.dart';

Element? findElementByOid(int oid) {
  final root = WidgetsBinding.instance.rootElement;
  if (root == null) return null;

  Element? found;
  void visitor(Element element) {
    if (found != null) return;
    if (ElementIdentity.matches(element, oid)) {
      found = element;
      return;
    }
    element.visitChildren(visitor);
  }

  root.visitChildren(visitor);
  return found;
}
