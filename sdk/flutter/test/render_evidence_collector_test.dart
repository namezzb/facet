import 'package:facet_flutter/src/element_identity.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facet_flutter/src/render_evidence_collector.dart';

Widget host(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: Center(child: SizedBox(width: 200, height: 200, child: child)),
);
Map<String, dynamic> nodeFor(
  WidgetTester tester,
  Map<String, dynamic> scene,
  Key key,
) {
  final oid = ElementIdentity.of(tester.element(find.byKey(key)));
  return (scene['nodes'] as List).cast<Map<String, dynamic>>().firstWhere(
    (n) => (n['ownerOids'] as List).contains(oid),
  );
}

Map<String, dynamic> paint(
  Map<String, dynamic> scene,
  Map<String, dynamic> node,
) => (scene['paintTemplates'] as List)[node['paint']] as Map<String, dynamic>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(RenderEvidenceCollector.observeFrames);
  testWidgets(
    'custom opacity painters cannot hide their uncertainty with an inherited zero',
    (tester) async {
      const key = ValueKey('custom-opacity');
      await tester.pumpWidget(
        host(
          const CustomOpacity(
            key: key,
            child: ColoredBox(color: Colors.red),
          ),
        ),
      );
      final scene = RenderEvidenceCollector.capture().single,
          row = nodeFor(tester, scene, key);
      expect(row['opacity'], 1);
      expect(row['hidden'], false);
      expect(paint(scene, row)['compositing']['state'], 'unknown');
    },
  );

  testWidgets(
    'physical DPR is not applied twice to render-view logical geometry',
    (tester) async {
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.resetDevicePixelRatio);
      const key = ValueKey('logical-fill');
      await tester.pumpWidget(
        View(
          view: tester.view,
          child: const Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: EdgeInsets.only(left: 12, top: 20),
                child: SizedBox(
                  width: 40,
                  height: 30,
                  child: ColoredBox(key: key, color: Colors.blue),
                ),
              ),
            ),
          ),
        ),
        wrapWithView: false,
      );
      final scene = RenderEvidenceCollector.capture().single;
      final node = nodeFor(tester, scene, key);
      expect(scene['devicePixelRatio'], 3);
      expect(node['localToRoot'], {
        'state': 'known',
        'value': [1.0, 0.0, 0.0, 1.0, 12.0, 20.0],
      });
      expect(node['frame'], {'x': 12.0, 'y': 20.0, 'w': 40.0, 'h': 30.0});
    },
  );

  testWidgets(
    'render color is current, independent of widget configuration and semantic projection',
    (tester) async {
      const key = ValueKey('fill');
      await tester.pumpWidget(
        host(const ColoredBox(key: key, color: Colors.blue)),
      );
      final render = tester.renderObject(find.byKey(key));
      final first = RenderEvidenceCollector.capture().single;
      expect(
        paint(
          first,
          nodeFor(tester, first, key),
        )['background']['value'][0]['colors'],
        ['#FF2196F3'],
      );
      (render as dynamic).color = Colors.red;
      final second = RenderEvidenceCollector.capture().single;
      expect(
        paint(
          second,
          nodeFor(tester, second, key),
        )['background']['value'][0]['colors'],
        ['#FFF44336'],
      );
      expect(second['pendingRenderWork'], true);
      expect((tester.widget(find.byKey(key)) as ColoredBox).color, Colors.blue);
      final noSemanticOwners = RenderEvidenceCollector.capture(
        ownerOids: {},
      ).single;
      expect(
        (noSemanticOwners['nodes'] as List).every(
          (n) => (n['ownerOids'] as List).isEmpty,
        ),
        true,
      );
      expect(
        (noSemanticOwners['paintTemplates'] as List).any(
          (p) => (p['background']['value'] as List?)?.isNotEmpty == true,
        ),
        true,
      );
    },
  );

  testWidgets(
    'foreground decoration and shader alpha remain one actual draw operation',
    (tester) async {
      const key = ValueKey('gradient');
      await tester.pumpWidget(
        host(
          const DecoratedBox(
            key: key,
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              color: Color(0x80000000),
              gradient: LinearGradient(colors: [Colors.red, Colors.blue]),
            ),
            child: SizedBox.expand(),
          ),
        ),
      );
      final scene = RenderEvidenceCollector.capture().single,
          facts = paint(scene, nodeFor(tester, scene, key));
      expect(facts['background']['value'], isEmpty);
      final fills = facts['foreground']['value'] as List;
      expect(fills, hasLength(1));
      expect(fills.single['kind'], 'linear-gradient');
      expect(fills.single['alpha'], closeTo(128 / 255, 0.000001));
      expect(facts['clipBounds'], {'state': 'known', 'value': null});
      expect(jsonDecode(jsonEncode(scene)), isA<Map>());
    },
  );

  testWidgets(
    'rounded clipping reports current radii while Clip.none has no mask',
    (tester) async {
      const key = ValueKey('clip');
      Widget build(Clip behavior) => host(
        ClipRRect(
          key: key,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.elliptical(12, 20),
            bottomRight: Radius.circular(30),
          ),
          clipBehavior: behavior,
          child: const ColoredBox(color: Colors.blue),
        ),
      );
      await tester.pumpWidget(build(Clip.antiAlias));
      var scene = RenderEvidenceCollector.capture().single;
      expect(paint(scene, nodeFor(tester, scene, key))['clipRadii']['value'], [
        12.0,
        20.0,
        0.0,
        0.0,
        30.0,
        30.0,
        0.0,
        0.0,
      ]);
      await tester.pumpWidget(build(Clip.none));
      scene = RenderEvidenceCollector.capture().single;
      expect(
        paint(scene, nodeFor(tester, scene, key))['clipBounds']['value'],
        null,
      );
    },
  );

  testWidgets('custom clipper and painter are not invoked by collection', (
    tester,
  ) async {
    final clipper = CountingClipper(), painter = CountingPainter();
    const key = ValueKey('clip'), paintKey = ValueKey('paint');
    await tester.pumpWidget(
      host(
        ClipRect(
          key: key,
          clipper: clipper,
          child: CustomPaint(
            key: paintKey,
            painter: painter,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    final clips = clipper.calls, paints = painter.calls;
    final scene = RenderEvidenceCollector.capture().single;
    expect(
      paint(scene, nodeFor(tester, scene, key))['compositing']['state'],
      'unknown',
    );
    expect(
      paint(scene, nodeFor(tester, scene, paintKey))['compositing']['state'],
      'unknown',
    );
    expect(clipper.calls, clips);
    expect(painter.calls, paints);
  });

  testWidgets(
    'custom Stack painting never inherits the stock child-order assertion',
    (tester) async {
      await tester.pumpWidget(
        host(
          const CustomStack(
            children: [
              ColoredBox(color: Colors.red),
              ColoredBox(color: Colors.blue),
            ],
          ),
        ),
      );
      final scene = RenderEvidenceCollector.capture().single;
      final custom = (scene['nodes'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((n) => n['renderType'] == 'CustomRenderStack');
      expect(paint(scene, custom)['childOrder']['state'], 'unknown');
      expect(custom['children'], hasLength(2));
    },
  );

  testWidgets(
    'Stack without layout overflow does not invent a rectangular clip',
    (tester) async {
      const key = ValueKey('stack');
      await tester.pumpWidget(
        host(
          Stack(
            key: key,
            clipBehavior: Clip.hardEdge,
            children: [
              SizedBox(
                width: 50,
                height: 50,
                child: Transform.translate(
                  offset: const Offset(300, 0),
                  child: const ColoredBox(color: Colors.red),
                ),
              ),
            ],
          ),
        ),
      );
      final scene = RenderEvidenceCollector.capture().single;
      expect(
        paint(scene, nodeFor(tester, scene, key))['clipBounds']['value'],
        null,
      );
    },
  );

  testWidgets(
    'indexed stacks preserve hidden render branches and stable render identities',
    (tester) async {
      await tester.pumpWidget(
        host(
          IndexedStack(
            index: 1,
            children: const [
              ColoredBox(color: Colors.red),
              ColoredBox(color: Colors.blue),
            ],
          ),
        ),
      );
      final first = RenderEvidenceCollector.capture().single,
          second = RenderEvidenceCollector.capture().single;
      expect((first['nodes'] as List).any((n) => n['hidden'] == true), true);
      expect(
        (first['nodes'] as List).map((n) => n['id']),
        (second['nodes'] as List).map((n) => n['id']),
      );
      expect(second['generation'], greaterThan(first['generation'] as int));
      expect(first['epoch'], second['epoch']);
    },
  );

  testWidgets(
    'hidden dirty render objects do not make a settled frame perpetually pending',
    (tester) async {
      await tester.pumpWidget(
        host(
          const Stack(
            children: [
              Offstage(
                child: ColoredBox(
                  color: Colors.red,
                  child: SizedBox(width: 40, height: 40),
                ),
              ),
              Opacity(
                opacity: 0,
                child: ColoredBox(
                  color: Colors.blue,
                  child: SizedBox(width: 40, height: 40),
                ),
              ),
              ColoredBox(
                color: Colors.green,
                child: SizedBox(width: 40, height: 40),
              ),
            ],
          ),
        ),
      );
      final scene = RenderEvidenceCollector.capture().single;
      expect(scene['pendingRenderWork'], false);
      expect(scene['hasScheduledFrame'], false);
    },
  );

  testWidgets('animated opacity uses the current render animation value', (
    tester,
  ) async {
    const key = ValueKey('fade');
    Widget build(double opacity) => host(
      AnimatedOpacity(
        key: key,
        opacity: opacity,
        duration: const Duration(seconds: 1),
        child: const ColoredBox(color: Colors.red),
      ),
    );
    await tester.pumpWidget(build(1));
    await tester.pumpWidget(build(0));
    await tester.pump(const Duration(milliseconds: 300));
    final scene = RenderEvidenceCollector.capture().single;
    final n = (scene['nodes'] as List).firstWhere(
      (n) => n['renderType'] == 'RenderAnimatedOpacity',
    );
    expect(n['opacity'], greaterThan(0));
    expect(n['opacity'], lessThan(1));
  });

  testWidgets(
    'an unnotified animation value cannot replace the already painted layer alpha',
    (tester) async {
      final animation = SilentAnimation();
      await tester.pumpWidget(
        host(
          FadeTransition(
            opacity: animation,
            child: const ColoredBox(color: Colors.red),
          ),
        ),
      );
      animation.current = 1;
      final scene = RenderEvidenceCollector.capture().single;
      final n = (scene['nodes'] as List).firstWhere(
        (n) => n['renderType'] == 'RenderAnimatedOpacity',
      );
      expect(n['opacity'], closeTo(128 / 255, 0.000001));
      expect(scene['pendingRenderWork'], false);
    },
  );

  testWidgets('singular transforms do not become invented screen coordinates', (
    tester,
  ) async {
    const key = ValueKey('color');
    await tester.pumpWidget(
      host(
        Transform(
          transform: Matrix4.zero(),
          child: const ColoredBox(key: key, color: Colors.red),
        ),
      ),
    );
    final scene = RenderEvidenceCollector.capture().single;
    expect(nodeFor(tester, scene, key)['localToRoot']['state'], 'unknown');
    expect(() => jsonEncode(scene), returnsNormally);
  });

  testWidgets(
    'paint templates deduplicate repeats and render budget truncation is explicit',
    (tester) async {
      await tester.pumpWidget(
        host(
          Column(
            children: List.generate(
              100,
              (_) => const SizedBox(
                height: 1,
                child: ColoredBox(color: Colors.red),
              ),
            ),
          ),
        ),
      );
      final scene = RenderEvidenceCollector.capture().single;
      expect(
        (scene['paintTemplates'] as List).length,
        lessThan((scene['nodes'] as List).length ~/ 4),
      );
      final bounded = RenderEvidenceCollector.capture(maxNodes: 5).single;
      expect(bounded['truncated'], true);
      expect(bounded['nodes'], hasLength(5));
    },
  );

  testWidgets(
    'decal gradients cannot prove opaque coverage outside their shader range',
    (tester) async {
      const key = ValueKey('gradient');
      await tester.pumpWidget(
        host(
          const DecoratedBox(
            key: key,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [Colors.red, Colors.blue],
                tileMode: TileMode.decal,
              ),
            ),
          ),
        ),
      );
      final scene = RenderEvidenceCollector.capture().single;
      expect(
        paint(scene, nodeFor(tester, scene, key))['background']['state'],
        'unknown',
      );
    },
  );

  testWidgets('almost opaque colors remain non-opaque after ARGB encoding', (
    tester,
  ) async {
    const key = ValueKey('color');
    await tester.pumpWidget(
      host(ColoredBox(key: key, color: Colors.blue.withValues(alpha: 0.9999))),
    );
    final scene = RenderEvidenceCollector.capture().single;
    expect(
      paint(
        scene,
        nodeFor(tester, scene, key),
      )['background']['value'][0]['colors'][0],
      startsWith('#FE'),
    );
  });
}

class CountingClipper extends CustomClipper<Rect> {
  int calls = 0;
  @override
  Rect getClip(Size size) {
    calls++;
    return Offset.zero & size;
  }

  @override
  bool shouldReclip(covariant CustomClipper<Rect> oldClipper) => false;
}

class CountingPainter extends CustomPainter {
  int calls = 0;
  @override
  void paint(Canvas canvas, Size size) {
    calls++;
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class CustomRenderStack extends RenderStack {
  CustomRenderStack() : super(textDirection: TextDirection.ltr);
}

class CustomStack extends MultiChildRenderObjectWidget {
  const CustomStack({super.children});
  @override
  RenderObject createRenderObject(BuildContext context) => CustomRenderStack();
}

class SilentAnimation extends Animation<double> {
  double current = 0.5;
  @override
  double get value => current;
  @override
  AnimationStatus get status => AnimationStatus.completed;
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
  @override
  void addStatusListener(AnimationStatusListener listener) {}
  @override
  void removeStatusListener(AnimationStatusListener listener) {}
}

class CustomOpacity extends SingleChildRenderObjectWidget {
  const CustomOpacity({super.key, super.child});
  @override
  RenderObject createRenderObject(BuildContext context) =>
      CustomRenderOpacity();
}

class CustomRenderOpacity extends RenderOpacity {
  CustomRenderOpacity() : super(opacity: 0);
  @override
  void paint(PaintingContext context, Offset offset) {
    context.canvas.drawRect(offset & size, Paint()..color = Colors.blue);
  }
}
