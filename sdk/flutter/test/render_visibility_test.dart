import 'dart:math' as math;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facet_flutter/src/element_collector.dart';

List<Map<String, dynamic>> flatten(List<Map<String, dynamic>> items) => [
  for (final item in items) ...[
    item,
    ...flatten((item['subitems'] as List).cast<Map<String, dynamic>>()),
  ],
];

Map<String, dynamic> node(String cls) => flatten(
  ElementCollector.collectTree(),
).firstWhere((item) => item['cls'] == cls);

Widget host(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: Center(child: child),
);

class ExtendedClipper extends CustomClipper<Rect> {
  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(-10, -10, size.width + 20, size.height + 20);
  @override
  bool shouldReclip(ExtendedClipper oldClipper) => false;
}

void main() {
  testWidgets('unkeyed opacity render owner survives summary filtering', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(const Opacity(opacity: 0, child: Text('hidden'))),
    );
    expect(node('Opacity')['alpha'], 0);
    expect(node('Text')['alpha'], 1);
  });

  testWidgets(
    'animation keeps current alpha until the last frame and emits it once',
    (tester) async {
      Widget scene(double opacity) => host(
        AnimatedOpacity(
          key: const ValueKey('animation'),
          opacity: opacity,
          duration: const Duration(seconds: 1),
          child: const Text('fading'),
        ),
      );
      await tester.pumpWidget(scene(1));
      await tester.pumpWidget(scene(0));
      await tester.pump(const Duration(milliseconds: 500));
      expect(node('AnimatedOpacity')['alpha'], 1);
      // Flutter composes opacity as an 8-bit layer alpha.
      expect(node('FadeTransition')['alpha'], 128 / 255);
      final changed = flatten(
        ElementCollector.collectTree(),
      ).where((n) => n['alpha'] != 1);
      expect(changed, hasLength(1));
      await tester.pump(const Duration(milliseconds: 500));
      expect(node('FadeTransition')['alpha'], 0);
    },
  );

  testWidgets(
    'default ClipRect survives filtering and publishes bounds clipping',
    (tester) async {
      await tester.pumpWidget(
        host(const ClipRect(child: SizedBox(width: 40, height: 30))),
      );
      expect(node('ClipRect')['clipsToBounds'], true);
    },
  );

  testWidgets('disabled and custom clipping do not assert clipping to bounds', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        const ClipRect(
          clipBehavior: Clip.none,
          child: SizedBox(width: 40, height: 30),
        ),
      ),
    );
    expect(node('ClipRect')['clipsToBounds'], false);
    await tester.pumpWidget(
      host(
        ClipRect(
          clipper: ExtendedClipper(),
          child: const SizedBox(width: 40, height: 30),
        ),
      ),
    );
    expect(node('ClipRect').containsKey('clipsToBounds'), false);
  });

  testWidgets(
    'transformed clipping uses all four corners of the global bounds',
    (tester) async {
      await tester.pumpWidget(
        host(
          Transform.rotate(
            angle: math.pi / 2,
            child: Transform.scale(
              scale: 2,
              child: const ClipRect(child: SizedBox(width: 40, height: 30)),
            ),
          ),
        ),
      );
      final frame = node('ClipRect')['frame'] as Map;
      expect(frame['width'], closeTo(60, 0.001));
      expect(frame['height'], closeTo(80, 0.001));
      expect(frame['x'], closeTo(370, 0.001));
      expect(frame['y'], closeTo(260, 0.001));
    },
  );

  testWidgets('Offstage render owner is retained even with zero layout size', (
    tester,
  ) async {
    await tester.pumpWidget(host(const Offstage(child: Text('offstage'))));
    expect(node('Offstage')['isHidden'], true);
  });

  testWidgets(
    'Visibility replacement stays visible while retained child is hidden',
    (tester) async {
      await tester.pumpWidget(
        host(
          const Visibility(
            key: ValueKey('visibility'),
            visible: false,
            replacement: Text('replacement'),
            child: Text('original'),
          ),
        ),
      );
      expect(node('Visibility')['isHidden'], false);
      expect(node('Text')['text'], 'replacement');
      await tester.pumpWidget(
        host(
          const Visibility(
            key: ValueKey('visibility'),
            visible: false,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: Text('retained'),
          ),
        ),
      );
      expect(node('Visibility')['isHidden'], true);
      expect(node('Text')['text'], 'retained');
    },
  );

  testWidgets('sliver opacity remains attached to its render owner', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        const CustomScrollView(
          slivers: [
            SliverOpacity(
              opacity: 0.25,
              sliver: SliverToBoxAdapter(child: Text('sliver')),
            ),
          ],
        ),
      ),
    );
    expect(node('SliverOpacity')['alpha'], 64 / 255);
  });
}
