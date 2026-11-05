import 'dart:ui' as ui;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facet_flutter/src/framework_snapshot.dart';
import 'package:facet_flutter/src/render_evidence_collector.dart';
import 'package:facet_flutter/src/element_identity.dart';
import 'package:facet_flutter/src/element_finder.dart';

List<Map> flatten(List items) => [
  for (final item in items) ...[
    item as Map,
    ...flatten(item['subitems'] as List),
  ],
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(RenderEvidenceCollector.observeFrames);
  testWidgets(
    'one envelope binds semantic owner IDs and render facts from the same view',
    (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('owner'),
        ),
      );
      final captured = FrameworkSnapshot.capture();
      final view = (captured['views'] as List).single as Map;
      expect(view['viewId'], tester.view.viewId);
      final items = flatten(view['items'] as List),
          scene = view['renderScene'] as Map;
      final ids = items.map((n) => n['oid']).toSet();
      expect(items.any((n) => n['text'] == 'owner'), true);
      expect(
        (scene['nodes'] as List)
            .expand((n) => n['ownerOids'] as List)
            .every(ids.contains),
        true,
      );
      expect(scene['epoch'], captured['epoch']);
      expect(scene['frameSequence'], greaterThan(0));
    },
  );

  testWidgets(
    'two views are captured independently even when declaration order is reversed',
    (tester) async {
      final second = _SecondView(tester.view);
      await tester.pumpWidget(
        ViewCollection(
          views: [
            View(
              view: second,
              child: const Directionality(
                textDirection: TextDirection.ltr,
                child: Text('second'),
              ),
            ),
            View(
              view: tester.view,
              child: const Directionality(
                textDirection: TextDirection.ltr,
                child: Text('first'),
              ),
            ),
          ],
        ),
        wrapWithView: false,
      );
      final captured = FrameworkSnapshot.capture(),
          views = (captured['views'] as List).cast<Map>();
      expect(views, hasLength(2));
      final allIds = <Object?>{};
      for (final view in views) {
        final items = flatten(view['items'] as List),
            text = view['viewId'] == second.viewId ? 'second' : 'first';
        expect(items.where((n) => n['cls'] == 'Text').map((n) => n['text']), [
          text,
        ]);
        for (final item in items) expect(allIds.add(item['oid']), true);
        expect((view['renderScene'] as Map)['viewId'], view['viewId']);
      }
      expect(captured['implicitViewId'], tester.view.viewId);
    },
  );

  testWidgets('recreated elements never reuse a retired wire identity', (
    tester,
  ) async {
    Widget build() => const Directionality(
      textDirection: TextDirection.ltr,
      child: Text('same'),
    );
    await tester.pumpWidget(build());
    final old = ElementIdentity.of(tester.element(find.byType(Text)));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(build());
    expect(ElementIdentity.of(tester.element(find.byType(Text))), isNot(old));
    expect(findElementByOid(old), null);
  });
}

class _SecondView extends TestFlutterView {
  _SecondView(TestFlutterView primary)
    : super(
        view: primary,
        platformDispatcher: primary.platformDispatcher,
        display: primary.display,
      );
  @override
  int get viewId => 310;
  @override
  void render(ui.Scene scene, {ui.Size? size}) {}
  @override
  void updateSemantics(ui.SemanticsUpdate update) {}
}
