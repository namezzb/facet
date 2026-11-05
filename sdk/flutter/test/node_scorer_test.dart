import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facet_flutter/src/node_scorer.dart';
import 'package:facet_flutter/src/node_signals.dart';
import 'package:facet_flutter/src/widget_role.dart';

/// Helper to construct [NodeSignals] with sensible defaults.
/// Override individual fields to test specific signal combinations.
NodeSignals _signals({
  bool isLocalProject = false,
  WidgetRole widgetRole = WidgetRole.other,
  bool hasRenderObject = false,
  bool isRepaintBoundary = false,
  bool hasSize = false,
  Size? size,
  bool hasSemantics = false,
  String? semanticsLabel,
  bool hasClickHandler = false,
  bool hasLongClickHandler = false,
  bool hasText = false,
  bool hasValueKey = false,
  bool isScrollable = false,
  bool hasError = false,
  bool hasChildren = false,
  bool isVisible = true,
}) {
  return NodeSignals(
    isLocalProject: isLocalProject,
    widgetRole: widgetRole,
    hasRenderObject: hasRenderObject,
    isRepaintBoundary: isRepaintBoundary,
    hasSize: hasSize,
    size: size,
    hasSemantics: hasSemantics,
    semanticsLabel: semanticsLabel,
    hasClickHandler: hasClickHandler,
    hasLongClickHandler: hasLongClickHandler,
    hasText: hasText,
    hasValueKey: hasValueKey,
    isScrollable: isScrollable,
    hasError: hasError,
    hasChildren: hasChildren,
    isVisible: isVisible,
  );
}

void main() {
  final scorer = NodeScorer();

  // ======================================================================
  group('calculateScore — creation location signal', () {
    test('local project widget gets +100', () {
      final s = _signals(isLocalProject: true);
      // +100 (local) + 0 (other role) = 100
      expect(scorer.calculateScore(s), 100);
    });

    test('framework widget gets -50', () {
      final s = _signals(isLocalProject: false);
      // -50 (not local) + 0 (other role) = -50
      expect(scorer.calculateScore(s), -50);
    });
  });

  // ======================================================================
  group('calculateScore — widget role signal', () {
    test('leafRender adds +50', () {
      final s = _signals(isLocalProject: false, widgetRole: WidgetRole.leafRender);
      // -50 + 50 = 0
      expect(scorer.calculateScore(s), 0);
    });

    test('multiChildRender adds +40', () {
      final s = _signals(isLocalProject: false, widgetRole: WidgetRole.multiChildRender);
      // -50 + 40 = -10
      expect(scorer.calculateScore(s), -10);
    });

    test('singleChildRender adds +20', () {
      final s = _signals(isLocalProject: false, widgetRole: WidgetRole.singleChildRender);
      // -50 + 20 = -30
      expect(scorer.calculateScore(s), -30);
    });

    test('statelessLeaf adds +30', () {
      final s = _signals(isLocalProject: false, widgetRole: WidgetRole.statelessLeaf);
      // -50 + 30 = -20
      expect(scorer.calculateScore(s), -20);
    });

    test('statefulLeaf adds +30', () {
      final s = _signals(isLocalProject: false, widgetRole: WidgetRole.statefulLeaf);
      // -50 + 30 = -20
      expect(scorer.calculateScore(s), -20);
    });

    test('inheritedScope subtracts -30', () {
      final s = _signals(isLocalProject: false, widgetRole: WidgetRole.inheritedScope);
      // -50 + (-30) = -80
      expect(scorer.calculateScore(s), -80);
    });

    test('proxyWrapper subtracts -20', () {
      final s = _signals(isLocalProject: false, widgetRole: WidgetRole.proxyWrapper);
      // -50 + (-20) = -70
      expect(scorer.calculateScore(s), -70);
    });

    test('parentData subtracts -10', () {
      final s = _signals(isLocalProject: false, widgetRole: WidgetRole.parentData);
      // -50 + (-10) = -60
      expect(scorer.calculateScore(s), -60);
    });

    test('other adds 0', () {
      final s = _signals(isLocalProject: false, widgetRole: WidgetRole.other);
      // -50 + 0 = -50
      expect(scorer.calculateScore(s), -50);
    });
  });

  // ======================================================================
  group('calculateScore — render object signals', () {
    test('repaint boundary adds +30', () {
      final s = _signals(
        isLocalProject: false,
        hasRenderObject: true,
        isRepaintBoundary: true,
      );
      // -50 + 0 + 30 = -20
      expect(scorer.calculateScore(s), -20);
    });

    test('positive size adds +30', () {
      final s = _signals(
        isLocalProject: false,
        hasRenderObject: true,
        hasSize: true,
        size: const Size(100, 200),
      );
      // -50 + 0 + 30 = -20
      expect(scorer.calculateScore(s), -20);
    });

    test('zero size subtracts -30', () {
      final s = _signals(
        isLocalProject: false,
        hasRenderObject: true,
        hasSize: true,
        size: Size.zero,
      );
      // -50 + 0 + (-30) = -80
      expect(scorer.calculateScore(s), -80);
    });

    test('repaint boundary + positive size stack', () {
      final s = _signals(
        isLocalProject: false,
        hasRenderObject: true,
        isRepaintBoundary: true,
        hasSize: true,
        size: const Size(100, 100),
      );
      // -50 + 0 + 30 + 30 = 10
      expect(scorer.calculateScore(s), 10);
    });

    test('hasSize without size object does not add score', () {
      final s = _signals(
        isLocalProject: false,
        hasRenderObject: true,
        hasSize: true,
        size: null, // no size object
      );
      // -50 + 0 + 0 = -50 (hasSize alone without size object)
      expect(scorer.calculateScore(s), -50);
    });
  });

  // ======================================================================
  group('calculateScore — semantics signal', () {
    test('semantics with non-empty label adds +20', () {
      final s = _signals(
        isLocalProject: false,
        hasSemantics: true,
        semanticsLabel: 'Submit',
      );
      // -50 + 0 + 20 = -30
      expect(scorer.calculateScore(s), -30);
    });

    test('semantics with empty label does NOT add score', () {
      final s = _signals(
        isLocalProject: false,
        hasSemantics: true,
        semanticsLabel: '',
      );
      // -50 + 0 + 0 = -50
      expect(scorer.calculateScore(s), -50);
    });

    test('semantics without label does NOT add score', () {
      final s = _signals(
        isLocalProject: false,
        hasSemantics: true,
        semanticsLabel: null,
      );
      // -50 + 0 + 0 = -50
      expect(scorer.calculateScore(s), -50);
    });

    test('no semantics does NOT add score', () {
      final s = _signals(
        isLocalProject: false,
        hasSemantics: false,
        semanticsLabel: 'ignored',
      );
      // -50 + 0 + 0 = -50 (label ignored when hasSemantics is false)
      expect(scorer.calculateScore(s), -50);
    });
  });

  // ======================================================================
  group('calculateScore — override signals (cap at forceKeepScore=100)', () {
    test('click handler caps score at 100', () {
      final s = _signals(
        isLocalProject: false,
        widgetRole: WidgetRole.other,
        hasClickHandler: true,
      );
      // base: -50 + 0 = -50; override caps to 100
      expect(scorer.calculateScore(s), 100);
    });

    test('long click handler caps score at 100', () {
      final s = _signals(
        isLocalProject: false,
        widgetRole: WidgetRole.other,
        hasLongClickHandler: true,
      );
      expect(scorer.calculateScore(s), 100);
    });

    test('text content caps score at 100', () {
      final s = _signals(
        isLocalProject: false,
        widgetRole: WidgetRole.other,
        hasText: true,
      );
      expect(scorer.calculateScore(s), 100);
    });

    test('ValueKey caps score at 100', () {
      final s = _signals(
        isLocalProject: false,
        widgetRole: WidgetRole.other,
        hasValueKey: true,
      );
      expect(scorer.calculateScore(s), 100);
    });

    test('scrollable caps score at 100', () {
      final s = _signals(
        isLocalProject: false,
        widgetRole: WidgetRole.other,
        isScrollable: true,
      );
      expect(scorer.calculateScore(s), 100);
    });

    test('override does NOT reduce score above 100', () {
      // Local project leafRender: +100 + 50 = 150, already > 100
      final s = _signals(
        isLocalProject: true,
        widgetRole: WidgetRole.leafRender,
        hasClickHandler: true,
      );
      // 150 is NOT capped down to 100 — cap only raises, never lowers
      expect(scorer.calculateScore(s), 150);
    });

    test('multiple overrides still cap at 100', () {
      final s = _signals(
        isLocalProject: false,
        widgetRole: WidgetRole.inheritedScope,
        hasClickHandler: true,
        hasText: true,
        hasValueKey: true,
      );
      // base: -50 + (-30) = -80; override caps to 100
      expect(scorer.calculateScore(s), 100);
    });
  });

  // ======================================================================
  group('calculateScore — error override (cap at errorForceKeepScore=200)', () {
    test('error caps score at 200', () {
      final s = _signals(
        isLocalProject: false,
        widgetRole: WidgetRole.other,
        hasError: true,
      );
      // base: -50 + 0 = -50; error caps to 200
      expect(scorer.calculateScore(s), 200);
    });

    test('error does NOT reduce score above 200', () {
      // Construct an impossible-but-valid score > 200:
      // local (+100) + leafRender (+50) + repaintBoundary (+30) +
      // positiveSize (+30) + semantics (+20) = 230
      final s = _signals(
        isLocalProject: true,
        widgetRole: WidgetRole.leafRender,
        isRepaintBoundary: true,
        hasSize: true,
        size: const Size(100, 100),
        hasSemantics: true,
        semanticsLabel: 'label',
        hasError: true,
      );
      // 100+50+30+30+20 = 230; error cap is 200 but 230 > 200, no reduction
      expect(scorer.calculateScore(s), 230);
    });

    test('error override beats regular override', () {
      final s = _signals(
        isLocalProject: false,
        widgetRole: WidgetRole.other,
        hasClickHandler: true,
        hasError: true,
      );
      // base: -50; click caps to 100; error caps to 200 (higher wins)
      expect(scorer.calculateScore(s), 200);
    });
  });

  // ======================================================================
  group('calculateScore — combined signals', () {
    test('local + leafRender = 150', () {
      final s = _signals(
        isLocalProject: true,
        widgetRole: WidgetRole.leafRender,
      );
      // 100 + 50 = 150
      expect(scorer.calculateScore(s), 150);
    });

    test('framework + inheritedScope + no children = -80', () {
      final s = _signals(
        isLocalProject: false,
        widgetRole: WidgetRole.inheritedScope,
      );
      // -50 + (-30) = -80
      expect(scorer.calculateScore(s), -80);
    });

    test('local + singleChildRender + repaintBoundary + positive size + semantics', () {
      final s = _signals(
        isLocalProject: true,
        widgetRole: WidgetRole.singleChildRender,
        hasRenderObject: true,
        isRepaintBoundary: true,
        hasSize: true,
        size: const Size(50, 50),
        hasSemantics: true,
        semanticsLabel: 'Container',
      );
      // 100 + 20 + 30 + 30 + 20 = 200
      expect(scorer.calculateScore(s), 200);
    });

    test('framework + statefulLeaf + zero size = -50', () {
      final s = _signals(
        isLocalProject: false,
        widgetRole: WidgetRole.statefulLeaf,
        hasRenderObject: true,
        hasSize: true,
        size: Size.zero,
      );
      // -50 + 30 + (-30) = -50
      expect(scorer.calculateScore(s), -50);
    });
  });

  // ======================================================================
  group('makeDecision', () {
    test('score >= keepThreshold (50) → keep', () {
      final s = _signals();
      expect(scorer.makeDecision(50, s), FilterDecision.keep);
      expect(scorer.makeDecision(51, s), FilterDecision.keep);
      expect(scorer.makeDecision(100, s), FilterDecision.keep);
      expect(scorer.makeDecision(200, s), FilterDecision.keep);
    });

    test('score < 50 with children → spliceThrough', () {
      final s = _signals(hasChildren: true);
      expect(scorer.makeDecision(49, s), FilterDecision.spliceThrough);
      expect(scorer.makeDecision(0, s), FilterDecision.spliceThrough);
      expect(scorer.makeDecision(-50, s), FilterDecision.spliceThrough);
      expect(scorer.makeDecision(-100, s), FilterDecision.spliceThrough);
    });

    test('score < 50 without children → filter', () {
      final s = _signals(hasChildren: false);
      expect(scorer.makeDecision(49, s), FilterDecision.filter);
      expect(scorer.makeDecision(0, s), FilterDecision.filter);
      expect(scorer.makeDecision(-50, s), FilterDecision.filter);
      expect(scorer.makeDecision(-100, s), FilterDecision.filter);
    });

    test('exact keepThreshold boundary → keep', () {
      final s = _signals();
      expect(scorer.makeDecision(NodeScorer.keepThreshold, s), FilterDecision.keep);
    });

    test('one below keepThreshold → spliceThrough or filter based on children', () {
      final withChildren = _signals(hasChildren: true);
      final withoutChildren = _signals(hasChildren: false);
      expect(
        scorer.makeDecision(NodeScorer.keepThreshold - 1, withChildren),
        FilterDecision.spliceThrough,
      );
      expect(
        scorer.makeDecision(NodeScorer.keepThreshold - 1, withoutChildren),
        FilterDecision.filter,
      );
    });
  });

  // ======================================================================
  group('makeDecision — invisible zero-size widgets', () {
    test('invisible + zero size + children → spliceThrough', () {
      final s = _signals(
        isVisible: false,
        hasSize: true,
        size: Size.zero,
        hasChildren: true,
      );
      // Invisible zero-size always spliceThrough regardless of score
      expect(scorer.makeDecision(100, s), FilterDecision.spliceThrough);
      expect(scorer.makeDecision(200, s), FilterDecision.spliceThrough);
    });

    test('invisible + zero size + no children → filter', () {
      final s = _signals(
        isVisible: false,
        hasSize: true,
        size: Size.zero,
        hasChildren: false,
      );
      // Invisible zero-size leaf → filter regardless of score
      expect(scorer.makeDecision(100, s), FilterDecision.filter);
      expect(scorer.makeDecision(200, s), FilterDecision.filter);
    });

    test('invisible + positive size → normal scoring applies', () {
      final s = _signals(
        isVisible: false,
        hasSize: true,
        size: const Size(100, 100),
        hasChildren: false,
      );
      // Not zero-size, so normal threshold applies
      expect(scorer.makeDecision(50, s), FilterDecision.keep);
      expect(scorer.makeDecision(49, s), FilterDecision.filter);
    });

    test('invisible + no size info → normal scoring applies', () {
      final s = _signals(
        isVisible: false,
        hasSize: false,
        hasChildren: false,
      );
      // hasSize=false → zero-size check skipped, normal threshold
      expect(scorer.makeDecision(50, s), FilterDecision.keep);
      expect(scorer.makeDecision(49, s), FilterDecision.filter);
    });

    test('visible + zero size → normal scoring applies', () {
      final s = _signals(
        isVisible: true,
        hasSize: true,
        size: Size.zero,
        hasChildren: true,
      );
      // isVisible=true → zero-size check skipped, normal threshold
      expect(scorer.makeDecision(50, s), FilterDecision.keep);
      expect(scorer.makeDecision(49, s), FilterDecision.spliceThrough);
    });
  });

  // ======================================================================
  group('evaluate — integration with real widget elements', () {
    testWidgets('Text widget is kept (hasText override)', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Hello World'),
        ),
      );

      final textElement = tester.element(find.byType(Text));
      final decision = scorer.evaluate(textElement);
      expect(decision, FilterDecision.keep);
    });

    testWidgets('Text signals include hasText=true', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Hello'),
        ),
      );

      final textElement = tester.element(find.byType(Text));
      final signals = scorer.collectSignals(textElement);
      expect(signals.hasText, isTrue);
      expect(signals.widgetRole, WidgetRole.statelessLeaf);
    });

    testWidgets('GestureDetector with onTap is kept (hasClickHandler override)', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GestureDetector(
            onTap: () {},
            child: const SizedBox(width: 50, height: 50),
          ),
        ),
      );

      final gdElement = tester.element(find.byType(GestureDetector));
      final decision = scorer.evaluate(gdElement);
      expect(decision, FilterDecision.keep);

      final signals = scorer.collectSignals(gdElement);
      expect(signals.hasClickHandler, isTrue);
    });

    testWidgets('GestureDetector without onTap is NOT click-kept', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GestureDetector(
            child: const SizedBox(width: 50, height: 50),
          ),
        ),
      );

      final gdElement = tester.element(find.byType(GestureDetector));
      final signals = scorer.collectSignals(gdElement);
      expect(signals.hasClickHandler, isFalse);
    });

    testWidgets('InheritedWidget collects inheritedScope role', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(),
        ),
      );

      final dirElement = tester.element(find.byType(Directionality));
      final signals = scorer.collectSignals(dirElement);
      expect(signals.widgetRole, WidgetRole.inheritedScope);
    });

    testWidgets('Column collects multiChildRender role', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(children: [SizedBox()]),
        ),
      );

      final colElement = tester.element(find.byType(Column));
      final signals = scorer.collectSignals(colElement);
      expect(signals.widgetRole, WidgetRole.multiChildRender);
      expect(signals.hasChildren, isTrue);
    });

    testWidgets('Expanded collects parentData role', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(children: [Expanded(child: SizedBox())]),
        ),
      );

      final expElement = tester.element(find.byType(Expanded));
      final signals = scorer.collectSignals(expElement);
      expect(signals.widgetRole, WidgetRole.parentData);
    });

    testWidgets('widget with ValueKey triggers hasValueKey', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(key: const ValueKey('my-key')),
        ),
      );

      final element = tester.element(find.byType(SizedBox).first);
      final signals = scorer.collectSignals(element);
      expect(signals.hasValueKey, isTrue);
    });

    testWidgets('widget with empty ValueKey does NOT trigger hasValueKey', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(key: const ValueKey('')),
        ),
      );

      final element = tester.element(find.byType(SizedBox).first);
      final signals = scorer.collectSignals(element);
      expect(signals.hasValueKey, isFalse);
    });

    testWidgets('ListView triggers isScrollable', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ListView(children: const [SizedBox(height: 10)]),
        ),
      );

      final element = tester.element(find.byType(ListView));
      final signals = scorer.collectSignals(element);
      expect(signals.isScrollable, isTrue);
    });

    testWidgets('Visibility(visible: false) sets isVisible=false', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Visibility(
            visible: false,
            child: SizedBox(width: 10, height: 10),
          ),
        ),
      );

      final element = tester.element(find.byType(Visibility));
      final signals = scorer.collectSignals(element);
      expect(signals.isVisible, isFalse);
    });

    testWidgets('Offstage(offstage: true) sets isVisible=false', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Offstage(
            offstage: true,
            child: SizedBox(width: 10, height: 10),
          ),
        ),
      );

      final element = tester.element(find.byType(Offstage));
      final signals = scorer.collectSignals(element);
      expect(signals.isVisible, isFalse);
    });

    testWidgets('hasChildren correctly detected', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(children: [SizedBox(), SizedBox()]),
        ),
      );

      final colElement = tester.element(find.byType(Column));
      final signals = scorer.collectSignals(colElement);
      expect(signals.hasChildren, isTrue);
    });

    testWidgets('leaf widget has hasChildren=false', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(),
        ),
      );

      final element = tester.element(find.byType(SizedBox));
      final signals = scorer.collectSignals(element);
      expect(signals.hasChildren, isFalse);
    });

    testWidgets('ElevatedButton triggers hasClickHandler', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ElevatedButton(
              onPressed: () {},
              child: const Text('Press'),
            ),
          ),
        ),
      );

      final element = tester.element(find.byType(ElevatedButton));
      final signals = scorer.collectSignals(element);
      expect(signals.hasClickHandler, isTrue);
    });

    testWidgets('GestureDetector with onLongPress triggers hasLongClickHandler', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GestureDetector(
            onLongPress: () {},
            child: const SizedBox(width: 50, height: 50),
          ),
        ),
      );

      final element = tester.element(find.byType(GestureDetector));
      final signals = scorer.collectSignals(element);
      expect(signals.hasLongClickHandler, isTrue);
    });

    testWidgets('ErrorWidget triggers hasError', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ErrorWidget(Exception('test error')),
        ),
      );

      final element = tester.element(find.byType(ErrorWidget));
      final signals = scorer.collectSignals(element);
      expect(signals.hasError, isTrue);
      expect(signals.widgetRole, WidgetRole.leafRender);
    });

    testWidgets('SelectableText triggers hasText', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: SelectableText('selectable content')),
        ),
      );

      final element = tester.element(find.byType(SelectableText));
      final signals = scorer.collectSignals(element);
      expect(signals.hasText, isTrue);
    });
  });

  // ======================================================================
  group('NodeScorer constants', () {
    test('weights are as documented', () {
      expect(NodeScorer.weightCreationLocation, 100);
      expect(NodeScorer.weightWidgetRole, 50);
      expect(NodeScorer.weightRenderObject, 30);
      expect(NodeScorer.weightSemantics, 20);
    });

    test('thresholds are as documented', () {
      expect(NodeScorer.keepThreshold, 50);
      expect(NodeScorer.forceKeepScore, 100);
      expect(NodeScorer.errorForceKeepScore, 200);
    });
  });
}
