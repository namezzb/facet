import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'element_finder.dart';

class ScreenshotCapture {
  static Future<String?> capture(int oid, {double maxPixelRatio = 2.0}) async {
    final element = findElementByOid(oid);
    if (element == null) return null;

    final renderObject = element.renderObject;
    if (renderObject is! RenderBox || !renderObject.hasSize) return null;

    try {
      final image = await _renderToImage(renderObject, maxPixelRatio);
      if (image == null) return null;

      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) return null;

      return base64Encode(byteData.buffer.asUint8List());
    } catch (_) {
      return null;
    }
  }

  static Future<ui.Image?> _renderToImage(
    RenderBox renderBox,
    double maxPixelRatio,
  ) async {
    final size = renderBox.size;
    if (size.isEmpty) return null;

    final ratio = maxPixelRatio.clamp(0.5, 3.0);
    final width = (size.width * ratio).ceil();
    final height = (size.height * ratio).ceil();

    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.scale(ratio);

      final context = _ScreenshotPaintingContext(canvas, Offset.zero);
      renderBox.paint(context, Offset.zero);
      context.stopRecordingIfNeeded();

      final picture = recorder.endRecording();
      final image = await picture.toImage(width, height);
      picture.dispose();
      return image;
    } catch (_) {
      return null;
    }
  }

}

class _ScreenshotPaintingContext extends PaintingContext {
  _ScreenshotPaintingContext(Canvas canvas, Offset offset)
      : _canvas = canvas,
        super(
          ContainerLayer(),
          Rect.fromLTWH(offset.dx, offset.dy, double.infinity, double.infinity),
        );

  final Canvas _canvas;

  @override
  Canvas get canvas => _canvas;

  @override
  void stopRecordingIfNeeded() {
    super.stopRecordingIfNeeded();
  }
}
