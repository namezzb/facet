import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facet_flutter/src/widget_role.dart';

// --- Custom test widgets for classification ---

class _TestInherited extends InheritedWidget {
  const _TestInherited({required super.child});
  @override
  bool updateShouldNotify(covariant InheritedWidget oldWidget) => false;
}

class _TestStateless extends StatelessWidget {
  const _TestStateless();
  @override
  Widget build(BuildContext context) => const SizedBox();
}

class _TestStateful extends StatefulWidget {
  const _TestStateful();
  @override
  State<_TestStateful> createState() => _TestStatefulState();
}

class _TestStatefulState extends State<_TestStateful> {
  @override
  Widget build(BuildContext context) => const SizedBox();
}

/// Minimal LeafRenderObjectWidget for testing.
class _TestLeafRender extends LeafRenderObjectWidget {
  const _TestLeafRender();
  @override
  RenderObject createRenderObject(BuildContext context) {
    return _FakeRenderBox();
  }
}

/// Fake render box that satisfies the abstract contract without needing
/// a real layout/paint pipeline — sufficient for `classifyWidgetRole`.
class _FakeRenderBox extends RenderBox {
  @override
  void performLayout() {
    size = constraints.smallest;
  }
}

void main() {
  group('classifyWidgetRole', () {
    // ------------------------------------------------------------------
    // InheritedWidget → inheritedScope
    // ------------------------------------------------------------------
    test('InheritedWidget subclass → inheritedScope', () {
      const widget = _TestInherited(child: SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.inheritedScope);
    });

    test('Theme → statelessLeaf (Flutter 3.44+)', () {
      // In Flutter 3.44+, Theme is StatelessWidget (not InheritedTheme).
      final widget = Theme(data: ThemeData(), child: const SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.statelessLeaf);
    });

    test('MediaQuery → inheritedScope', () {
      final widget = MediaQuery(
        data: const MediaQueryData(),
        child: const SizedBox(),
      );
      expect(classifyWidgetRole(widget), WidgetRole.inheritedScope);
    });

    test('Directionality → inheritedScope', () {
      const widget = Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(),
      );
      expect(classifyWidgetRole(widget), WidgetRole.inheritedScope);
    });

    // ------------------------------------------------------------------
    // ParentDataWidget → parentData
    // ------------------------------------------------------------------
    test('Expanded → parentData', () {
      const widget = Expanded(child: SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.parentData);
    });

    test('Flexible → parentData', () {
      const widget = Flexible(child: SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.parentData);
    });

    test('Positioned → parentData', () {
      const widget = Positioned(left: 0, child: SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.parentData);
    });

    // ------------------------------------------------------------------
    // ProxyWidget (non-Inherited, non-ParentData) → proxyWrapper
    // ------------------------------------------------------------------
    test('KeyedSubtree → statelessLeaf (Flutter 3.44+)', () {
      // In Flutter 3.44+, KeyedSubtree is StatelessWidget.
      final widget = KeyedSubtree(
        key: const Key('k'),
        child: const SizedBox(),
      );
      expect(classifyWidgetRole(widget), WidgetRole.statelessLeaf);
    });

    // ------------------------------------------------------------------
    // LeafRenderObjectWidget → leafRender
    // ------------------------------------------------------------------
    test('custom LeafRenderObjectWidget → leafRender', () {
      const widget = _TestLeafRender();
      expect(classifyWidgetRole(widget), WidgetRole.leafRender);
    });

    test('ErrorWidget → leafRender', () {
      final widget = ErrorWidget(Exception('boom'));
      expect(classifyWidgetRole(widget), WidgetRole.leafRender);
    });

    // ------------------------------------------------------------------
    // MultiChildRenderObjectWidget → multiChildRender
    // ------------------------------------------------------------------
    test('Row → multiChildRender', () {
      const widget = Row(children: []);
      expect(classifyWidgetRole(widget), WidgetRole.multiChildRender);
    });

    test('Column → multiChildRender', () {
      const widget = Column(children: []);
      expect(classifyWidgetRole(widget), WidgetRole.multiChildRender);
    });

    test('Stack → multiChildRender', () {
      const widget = Stack(children: []);
      expect(classifyWidgetRole(widget), WidgetRole.multiChildRender);
    });

    test('Flex → multiChildRender', () {
      const widget = Flex(direction: Axis.horizontal, children: []);
      expect(classifyWidgetRole(widget), WidgetRole.multiChildRender);
    });

    // ------------------------------------------------------------------
    // SingleChildRenderObjectWidget → singleChildRender
    // ------------------------------------------------------------------
    test('Padding → singleChildRender', () {
      const widget = Padding(padding: EdgeInsets.zero, child: SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.singleChildRender);
    });

    test('Center → singleChildRender', () {
      const widget = Center(child: SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.singleChildRender);
    });

    test('Align → singleChildRender', () {
      const widget = Align(child: SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.singleChildRender);
    });

    test('SizedBox → singleChildRender', () {
      const widget = SizedBox();
      expect(classifyWidgetRole(widget), WidgetRole.singleChildRender);
    });

    test('Opacity → singleChildRender', () {
      const widget = Opacity(opacity: 0.5, child: SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.singleChildRender);
    });

    // ------------------------------------------------------------------
    // StatelessWidget → statelessLeaf
    // ------------------------------------------------------------------
    test('Text → statelessLeaf', () {
      const widget = Text('hello');
      expect(classifyWidgetRole(widget), WidgetRole.statelessLeaf);
    });

    test('custom StatelessWidget → statelessLeaf', () {
      const widget = _TestStateless();
      expect(classifyWidgetRole(widget), WidgetRole.statelessLeaf);
    });

    // ------------------------------------------------------------------
    // StatefulWidget → statefulLeaf
    // ------------------------------------------------------------------
    test('custom StatefulWidget → statefulLeaf', () {
      const widget = _TestStateful();
      expect(classifyWidgetRole(widget), WidgetRole.statefulLeaf);
    });

    test('GestureDetector → statelessLeaf', () {
      // In Flutter 3.44+, GestureDetector is StatelessWidget.
      final widget = GestureDetector(onTap: () {}, child: const SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.statelessLeaf);
    });

    test('MaterialApp → statefulLeaf', () {
      const widget = MaterialApp(home: SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.statefulLeaf);
    });

    // ------------------------------------------------------------------
    // Priority: InheritedWidget checked before ProxyWidget
    // ------------------------------------------------------------------
    test('InheritedWidget checked before ProxyWidget (Directionality)', () {
      // Directionality is InheritedWidget → ProxyWidget.
      // The classifier should return inheritedScope, not proxyWrapper.
      const widget = Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(),
      );
      expect(classifyWidgetRole(widget), WidgetRole.inheritedScope);
    });

    test('ParentDataWidget wins over ProxyWidget when both match', () {
      // Expanded is ParentDataWidget → ProxyWidget.
      // The classifier should return parentData, not proxyWrapper.
      const widget = Expanded(child: SizedBox());
      expect(classifyWidgetRole(widget), WidgetRole.parentData);
    });
  });
}
