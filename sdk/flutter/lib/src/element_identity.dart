import 'package:flutter/widgets.dart';

/// Stable for the Element's lifetime; never recycled within this engine epoch.
/// identityHashCode can collide or be reused after collection, so it is not a wire ID.
class ElementIdentity {
  static final _ids = Expando<int>('facet-element-id');
  static int _next = 0;
  static int of(Element element) {
    final existing = _ids[element];
    if (existing != null) return existing;
    if (_next >= 0x7fffffff)
      throw StateError('Facet Element identity space exhausted');
    return _ids[element] = ++_next;
  }

  static bool matches(Element element, int oid) => _ids[element] == oid;
}
