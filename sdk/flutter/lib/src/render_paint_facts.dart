import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Facts from current render objects, never replaying a painter or custom clipper.
class RenderPaintFacts {
  static Map<String, dynamic> known(Object? value) => {
    'state': 'known',
    'value': value,
  };
  static Map<String, dynamic> unknown(String reason) => {
    'state': 'unknown',
    'reason': reason,
  };
  static Map<String, double> rect(Rect value) => {
    'x': value.left,
    'y': value.top,
    'w': value.width,
    'h': value.height,
  };
  static List<double> radii(RRect value) {
    final r = value.scaleRadii();
    return [
      r.tlRadiusX,
      r.tlRadiusY,
      r.trRadiusX,
      r.trRadiusY,
      r.brRadiusX,
      r.brRadiusY,
      r.blRadiusX,
      r.blRadiusY,
    ];
  }

  static final _ordinary = <Type>{
    RenderView,
    RenderConstrainedBox,
    RenderLimitedBox,
    RenderPadding,
    RenderPositionedBox,
    RenderFlex,
    RenderStack,
    RenderIndexedStack,
    RenderOffstage,
    RenderOpacity,
    RenderAnimatedOpacity,
    RenderClipRect,
    RenderClipRRect,
    RenderClipOval,
    RenderDecoratedBox,
    RenderPhysicalModel,
    RenderPhysicalShape,
    RenderSemanticsAnnotations,
    RenderExcludeSemantics,
    RenderMergeSemantics,
    RenderRepaintBoundary,
    RenderIgnorePointer,
    RenderAbsorbPointer,
    RenderPointerListener,
    RenderMouseRegion,
    RenderMetaData,
    RenderSemanticsGestureHandler,
    RenderFractionallySizedOverflowBox,
    RenderAspectRatio,
    RenderIntrinsicHeight,
    RenderIntrinsicWidth,
    RenderTransform,
    RenderCustomPaint,
    RenderParagraph,
    RenderImage,
    RenderSliverToBoxAdapter,
    RenderSliverPadding,
    RenderSliverOpacity,
    RenderSliverAnimatedOpacity,
    RenderSliverOffstage,
  };

  static bool isColoredBox(RenderObject render, Element? owner) =>
      owner?.widget.runtimeType == ColoredBox &&
      render.runtimeType.toString() == '_RenderColoredBox';

  static bool isDefaultRenderView(RenderObject render) {
    // Flutter 3.44's implicit View reuses this binding-owned RenderView. Its
    // subclass changes lifecycle only, not paint. Require the stock binding and
    // exact object identity as well as its private type; names alone are no proof.
    if (render.runtimeType.toString() != '_ReusableRenderView' ||
        WidgetsBinding.instance.runtimeType != WidgetsFlutterBinding)
      return false;
    // ignore: deprecated_member_use
    return identical(render, WidgetsBinding.instance.renderView);
  }

  static Map<String, dynamic> collect(
    RenderObject render,
    Element? owner,
    int childCount,
  ) {
    final colored = isColoredBox(render, owner);
    final supported =
        _ordinary.contains(render.runtimeType) ||
        colored ||
        isDefaultRenderView(render);
    final result = <String, dynamic>{
      'collector': 'flutter-render',
      'background': known(<Object>[]),
      'foreground': known(<Object>[]),
      'childOrder': supported
          ? known(List.generate(childCount, (i) => i))
          : unknown('custom-render-paint-order'),
      'compositing': supported
          ? known('source-over')
          : unknown('unsupported-render-compositing'),
      'clipBounds': known(null),
      'clipRadii': known(null),
      'childClipBounds': known(null),
    };
    if (!supported) return result;
    final bounds = render is RenderBox && render.hasSize
        ? Offset.zero & render.size
        : null;
    void gap(String reason) {
      result['compositing'] = unknown(reason);
    }

    void clip(RRect shape) {
      result['clipBounds'] = known(rect(shape.outerRect));
      result['clipRadii'] = known(radii(shape));
    }

    try {
      if (colored && bounds != null) {
        // ColoredBox's public render color reflects updates before/after animations;
        // widget configuration is only used to identify the framework-owned adapter.
        final color = (render as dynamic).color as Color;
        result['background'] = known([
          fill(bounds, List.filled(8, 0.0), [color], 'solid'),
        ]);
      } else if (render is RenderDecoratedBox && bounds != null) {
        final decoration = render.decoration;
        if (decoration.runtimeType != BoxDecoration) {
          gap('custom-decoration-painter');
          return result;
        }
        final box = decoration as BoxDecoration;
        if (box.backgroundBlendMode != null &&
            box.backgroundBlendMode != BlendMode.srcOver)
          gap('decoration-blend-mode');
        if (box.border != null &&
            box.border.runtimeType != Border &&
            box.border.runtimeType != BorderDirectional)
          gap('custom-border-painter');
        if (box.boxShadow?.any((shadow) => shadow.runtimeType != BoxShadow) ==
            true)
          gap('custom-shadow-painter');
        var area = bounds;
        final direction = render.configuration.textDirection;
        final border = box.border;
        if (border is Border ||
            (border is BorderDirectional && direction != null)) {
          final sides = border is Border
              ? [border.left, border.top, border.right, border.bottom]
              : direction == TextDirection.rtl
              ? [
                  (border as BorderDirectional).end,
                  border.top,
                  border.start,
                  border.bottom,
                ]
              : [
                  (border as BorderDirectional).start,
                  border.top,
                  border.end,
                  border.bottom,
                ];
          // Mirrors BoxDecoration's adjustment for an opaque outlined border.
          final inset = sides
              .map(
                (side) =>
                    (side.color.toARGB32() >> 24) == 255 &&
                        side.style == BorderStyle.solid
                    ? side.strokeInset / 2
                    : 0.0,
              )
              .toList();
          area = Rect.fromLTRB(
            area.left + inset[0],
            area.top + inset[1],
            area.right - inset[2],
            area.bottom - inset[3],
          );
        }
        RRect shape;
        if (box.shape == BoxShape.circle) {
          area = Rect.fromCircle(
            center: area.center,
            radius: area.shortestSide / 2,
          );
          shape = RRect.fromRectXY(area, area.width / 2, area.height / 2);
        } else {
          shape = (box.borderRadius?.resolve(direction) ?? BorderRadius.zero)
              .toRRect(area);
        }
        Map<String, dynamic> background;
        if (box.gradient != null) {
          final gradient = box.gradient!;
          final kind = gradientKind(gradient, direction);
          background = kind == null
              ? unknown('unsupported-gradient-coverage')
              : known([
                  fill(
                    area,
                    radii(shape),
                    gradient.colors,
                    kind,
                    alpha: box.color?.a ?? 1,
                  ),
                ]);
        } else {
          background = known(
            box.color == null
                ? <Object>[]
                : [
                    fill(area, radii(shape), [box.color!], 'solid'),
                  ],
          );
        }
        result[render.position == DecorationPosition.foreground
                ? 'foreground'
                : 'background'] =
            background;
      } else if (render is RenderClipRect &&
          bounds != null &&
          render.clipBehavior != Clip.none) {
        if (render.clipper != null)
          gap('custom-clipper-unobserved');
        else
          result['clipBounds'] = known(rect(bounds));
      } else if (render is RenderClipRRect &&
          bounds != null &&
          render.clipBehavior != Clip.none) {
        if (render.clipper != null)
          gap('custom-clipper-unobserved');
        else
          clip(
            render.borderRadius.resolve(render.textDirection).toRRect(bounds),
          );
      } else if (render is RenderClipOval &&
          bounds != null &&
          render.clipBehavior != Clip.none) {
        if (render.clipper != null)
          gap('custom-clipper-unobserved');
        else
          clip(RRect.fromRectXY(bounds, bounds.width / 2, bounds.height / 2));
      } else if (render is RenderPhysicalModel &&
          bounds != null &&
          render.child != null) {
        final shape = render.shape == BoxShape.circle
            ? RRect.fromRectXY(bounds, bounds.width / 2, bounds.height / 2)
            : (render.borderRadius ?? BorderRadius.zero).toRRect(bounds);
        result['background'] = known([
          fill(bounds, radii(shape), [render.color], 'solid'),
        ]);
        if (render.clipBehavior != Clip.none) clip(shape);
      } else if (render is RenderPhysicalShape &&
          bounds != null &&
          render.child != null) {
        final clipper = render.clipper;
        final shape = clipper.runtimeType == ShapeBorderClipper
            ? (clipper as ShapeBorderClipper).shape
            : null;
        if (shape?.runtimeType == RoundedRectangleBorder) {
          final rrect = (shape as RoundedRectangleBorder).borderRadius
              .resolve((clipper as ShapeBorderClipper).textDirection)
              .toRRect(bounds);
          result['background'] = known([
            fill(bounds, radii(rrect), [render.color], 'solid'),
          ]);
          if (render.clipBehavior != Clip.none) clip(rrect);
        } else {
          gap('physical-shape-path-unobserved');
        }
      }
      if (render.runtimeType == RenderStack ||
          render.runtimeType == RenderIndexedStack ||
          render.runtimeType == RenderFlex) {
        final children = <RenderObject>[];
        render.visitChildren(children.add);
        if (children.isNotEmpty) {
          // Exact adapter for these stock implementations: this getter returns
          // the same conditional rect used by paint(), not arbitrary custom clips.
          final observed = render.describeApproximatePaintClip(children.first);
          if (observed != null) result['clipBounds'] = known(rect(observed));
        }
      }
      if (render is RenderTransform && render.filterQuality != null)
        gap('transform-filter-unobserved');
      if (render is RenderCustomPaint &&
          (render.painter != null || render.foregroundPainter != null))
        gap('custom-painter-unobserved');
      if (render is RenderParagraph && !sourceOverText(render.text))
        gap('custom-text-paint');
    } catch (_) {
      gap('render-property-unavailable');
    }
    return result;
  }

  static String? gradientKind(Gradient gradient, TextDirection? direction) {
    if (gradient.colors.length < 2 || gradient.colors.length > 64) return null;
    final stops = gradient.stops;
    if (stops != null &&
        (stops.length != gradient.colors.length ||
            stops.any((x) => !x.isFinite || x < 0 || x > 1)))
      return null;
    if (stops != null)
      for (var i = 1; i < stops.length; i++) {
        if (stops[i] < stops[i - 1]) return null;
      }
    // Arbitrary gradient transforms can be singular or change shader coverage.
    if (gradient.transform != null) return null;
    if (gradient.runtimeType == LinearGradient) {
      final g = gradient as LinearGradient;
      return g.tileMode != TileMode.decal &&
              g.begin.resolve(direction) != g.end.resolve(direction)
          ? 'linear-gradient'
          : null;
    }
    if (gradient.runtimeType == RadialGradient) {
      final g = gradient as RadialGradient;
      return g.tileMode != TileMode.decal &&
              g.radius.isFinite &&
              g.radius > 0 &&
              g.focal == null &&
              g.focalRadius == 0
          ? 'radial-gradient'
          : null;
    }
    if (gradient.runtimeType == SweepGradient) {
      final g = gradient as SweepGradient;
      return g.tileMode != TileMode.decal &&
              g.startAngle.isFinite &&
              g.endAngle.isFinite &&
              g.endAngle > g.startAngle
          ? 'sweep-gradient'
          : null;
    }
    return null;
  }

  static bool sourceOverText(InlineSpan span) {
    if (span.runtimeType != TextSpan && span.runtimeType != WidgetSpan)
      return false;
    if ([
      span.style?.foreground,
      span.style?.background,
    ].any((paint) => paint != null && paint.blendMode != BlendMode.srcOver))
      return false;
    return span is! TextSpan || (span.children?.every(sourceOverText) ?? true);
  }

  static Map<String, dynamic> fill(
    Rect area,
    List<double> corners,
    List<Color> colors,
    String kind, {
    double alpha = 1,
  }) => {
    'frame': rect(area),
    'radii': corners,
    'colors': colors.map(color).toList(),
    'kind': kind,
    'alpha': alpha,
  };
  static String color(Color input) {
    final c = input.colorSpace == ui.ColorSpace.sRGB
        ? input
        : input.withValues(colorSpace: ui.ColorSpace.sRGB);
    var argb = c.toARGB32();
    if (c.a < 1 && (argb >> 24) == 255) argb = (argb & 0x00ffffff) | 0xfe000000;
    return '#${argb.toRadixString(16).padLeft(8, '0').toUpperCase()}';
  }
}
