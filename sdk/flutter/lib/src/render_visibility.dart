import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Visibility belongs to the element that owns the render object. Giving the
/// same opacity to its StatefulWidget aliases would multiply it more than once.
class RenderVisibility {
  static RenderObject? _ownedRenderObject(Element element) =>
      element is RenderObjectElement ? element.renderObject : null;

  static bool mustKeep(Element element) {
    final widget = element.widget;
    if (widget.runtimeType == Visibility &&
        (widget as Visibility).maintainState)
      return true;
    if (widget.runtimeType == SliverVisibility &&
        (widget as SliverVisibility).maintainState)
      return true;
    final render = _ownedRenderObject(element);
    return render is RenderOpacity ||
        render is RenderAnimatedOpacity ||
        render is RenderSliverOpacity ||
        render is RenderSliverAnimatedOpacity ||
        render is RenderOffstage ||
        render is RenderSliverOffstage ||
        render is RenderClipRect;
  }

  static double alpha(Element element) {
    final render = _ownedRenderObject(element);
    final painted = render == null ? null : paintedAlpha(render);
    if (painted != null) return painted;
    if (render.runtimeType == RenderOpacity)
      return (render as RenderOpacity).opacity;

    if (render.runtimeType == RenderSliverOpacity)
      return (render as RenderSliverOpacity).opacity;

    return 1.0;
  }

  /// Read the layer actually composed by the last frame, not an Animation getter
  /// that can change before it notifies the render object.
  static double? paintedAlpha(RenderObject render) {
    if (![
      RenderOpacity,
      RenderAnimatedOpacity,
      RenderSliverOpacity,
      RenderSliverAnimatedOpacity,
    ].contains(render.runtimeType))
      return null;
    // ignore: invalid_use_of_protected_member
    final layer = render.layer;
    if (layer is OpacityLayer && layer.alpha != null) return layer.alpha! / 255;
    if (render is RenderOpacity &&
        render.child != null &&
        !render.isRepaintBoundary)
      return 0;
    if (render is RenderAnimatedOpacity &&
        render.child != null &&
        !render.isRepaintBoundary)
      return 0;
    if (render is RenderSliverAnimatedOpacity &&
        render.child != null &&
        !render.isRepaintBoundary)
      return 0;
    if (render is RenderSliverOpacity && render.opacity == 0) return 0;
    return null;
  }

  static bool hidden(Element element) {
    // Without maintainState, Visibility builds its visible replacement. Hiding
    // that wrapper would incorrectly hide the replacement as well.
    final widget = element.widget;
    if (widget.runtimeType == Visibility &&
        (widget as Visibility).maintainState)
      return !widget.visible;
    if (widget.runtimeType == SliverVisibility &&
        (widget as SliverVisibility).maintainState)
      return !widget.visible;
    final render = _ownedRenderObject(element);
    if (render.runtimeType == RenderOffstage)
      return (render as RenderOffstage).offstage;
    if (render.runtimeType == RenderSliverOffstage)
      return (render as RenderSliverOffstage).offstage;
    return false;
  }

  /// The existing wire flag describes clipping to the node's bounds. A custom
  /// clipper can extend outside those bounds, so its presence is not proof.
  static bool? clipsToBounds(Element element) {
    final render = _ownedRenderObject(element);
    if (render.runtimeType != RenderClipRect) return null;
    final clip = render as RenderClipRect;
    if (clip.clipBehavior == Clip.none) return false;
    if (clip.clipper != null) return null;
    return true;
  }
}
