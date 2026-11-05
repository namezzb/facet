import 'dart:async';
import 'package:flutter/widgets.dart';
import 'element_finder.dart';

class HighlightService {
  static OverlayEntry? _activeOverlay;

  static bool highlight(int oid, {int durationMs = 1200}) {
    _activeOverlay?.remove();
    _activeOverlay = null;

    final element = findElementByOid(oid);
    if (element == null) return false;

    final renderObject = element.renderObject;
    if (renderObject is! RenderBox || !renderObject.hasSize) return false;

    final offset = renderObject.localToGlobal(Offset.zero);
    final size = renderObject.size;

    final overlay = _findOverlay();
    if (overlay == null) return false;

    final entry = OverlayEntry(
      builder: (context) => Positioned(
        left: offset.dx,
        top: offset.dy,
        width: size.width,
        height: size.height,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFFFF3B30), width: 2),
              color: const Color(0x335B8CFF),
            ),
          ),
        ),
      ),
    );

    overlay.insert(entry);
    _activeOverlay = entry;

    Timer(Duration(milliseconds: durationMs), () {
      entry.remove();
      if (_activeOverlay == entry) _activeOverlay = null;
    });

    return true;
  }

  static OverlayState? _findOverlay() {
    final rootElement = WidgetsBinding.instance.rootElement;
    if (rootElement == null) return null;

    OverlayState? overlayState;
    void visitor(Element element) {
      if (overlayState != null) return;
      if (element is StatefulElement && element.state is OverlayState) {
        overlayState = element.state as OverlayState;
        return;
      }
      element.visitChildren(visitor);
    }

    rootElement.visitChildren(visitor);
    return overlayState;
  }
}
