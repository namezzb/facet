import 'package:facet_flutter/src/element_identity.dart';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facet_flutter/src/hit_test_service.dart';

void main() {
  testWidgets('maps render owners once and keeps non-render path entries', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: Text('hit owner')))));
    final point = tester.getCenter(find.text('hit owner'));
    final hit = HitTestService.hitTestAt(point.dx, point.dy)!;
    expect(hit['status'], 'known');
    expect(hit['viewId'], tester.view.viewId);
    final entries = (hit['entries'] as List).cast<Map>();
    final paragraph = entries.firstWhere((e) => e['renderType'] == 'RenderParagraph');
    expect(paragraph['widgetType'], 'RichText');
    expect(paragraph['oid'], ElementIdentity.of(tester.element(find.byType(RichText))));
    final path = (hit['path'] as List).cast<Map>();
    expect(path.any((e) => e['mapped'] == false && e['reason'] == 'non-render-hit-target'), isTrue);
    expect(hit['visitedElements'], greaterThan(0));
  });

  testWidgets('retains mapped Slivers instead of dropping every non-RenderBox hit', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: CustomScrollView(slivers: [SliverToBoxAdapter(child: SizedBox(height: 200, child: Text('sliver')))])));
    final hit = HitTestService.hitTestAt(20, 20)!;
    expect((hit['entries'] as List).cast<Map>().any((e) => e['renderType'] == 'RenderSliverToBoxAdapter'), isTrue);
  });

  testWidgets('multiple views require an explicit id and return the selected view owner', (tester) async {
    final second = _SecondView(tester.view);
    await tester.pumpWidget(ViewCollection(views: [
      View(view: tester.view, child: const Directionality(textDirection: TextDirection.ltr, child: Text('first'))),
      View(view: second, child: const Directionality(textDirection: TextDirection.ltr, child: Text('second'))),
    ]), wrapWithView: false);
    expect(HitTestService.hitTestAt(10, 10)!['reason'], 'ambiguous-render-view');
    final hit = HitTestService.hitTestAt(10, 10, viewId: second.viewId)!;
    expect(hit['viewId'], second.viewId);
    final rich = find.descendant(of: find.byType(View).last, matching: find.byType(RichText));
    expect((hit['entries'] as List).cast<Map>().any((e) => e['oid'] == ElementIdentity.of(tester.element(rich))), isTrue);
    expect(HitTestService.hitTestAt(10, 10, viewId: 99999)!['reason'], 'render-view-not-found');
  });

  testWidgets('nonfinite coordinates never enter framework hit testing', (tester) async {
    await tester.pumpWidget(const SizedBox());
    expect(HitTestService.hitTestAt(double.nan, 0)!['reason'], 'invalid-point');
  });
}

class _SecondView extends TestFlutterView {
  _SecondView(TestFlutterView primary) : super(view: primary,
      platformDispatcher: primary.platformDispatcher,
      display: primary.display);
  @override int get viewId => 310;
  @override void render(ui.Scene scene, {ui.Size? size}) {}
  @override void updateSemantics(ui.SemanticsUpdate update) {}
}
