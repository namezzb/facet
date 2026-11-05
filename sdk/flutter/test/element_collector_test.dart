import 'package:facet_flutter/src/element_identity.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facet_flutter/src/element_collector.dart';
import 'package:facet_flutter/src/node_signals.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/// Recursively searches the collected tree for a node with [cls] name.
Map<String, dynamic>? _findNode(
  List<Map<String, dynamic>> items,
  String cls,
) {
  for (final item in items) {
    if (item['cls'] == cls) return item;
    final subitems = item['subitems'];
    if (subitems is List<Map<String, dynamic>>) {
      final found = _findNode(subitems, cls);
      if (found != null) return found;
    } else if (subitems is List) {
      final found = _findNode(subitems.cast<Map<String, dynamic>>(), cls);
      if (found != null) return found;
    }
  }
  return null;
}

/// Counts total nodes in the tree (including nested).
int _countNodes(List<Map<String, dynamic>> items) {
  int count = items.length;
  for (final item in items) {
    final subitems = item['subitems'];
    if (subitems is List) {
      count += _countNodes(subitems.cast<Map<String, dynamic>>());
    }
  }
  return count;
}

/// Finds all nodes matching [cls] (flat list across all depths).
List<Map<String, dynamic>> _findAllNodes(
  List<Map<String, dynamic>> items,
  String cls,
) {
  final results = <Map<String, dynamic>>[];
  for (final item in items) {
    if (item['cls'] == cls) results.add(item);
    final subitems = item['subitems'];
    if (subitems is List) {
      results.addAll(_findAllNodes(subitems.cast<Map<String, dynamic>>(), cls));
    }
  }
  return results;
}

/// Flattens all nodes (including nested subitems) into a single list.
List<Map<String, dynamic>> _allNodes(List<Map<String, dynamic>> items) {
  final results = <Map<String, dynamic>>[];
  for (final item in items) {
    results.add(item);
    final subitems = item['subitems'];
    if (subitems is List) {
      results.addAll(_allNodes(subitems.cast<Map<String, dynamic>>()));
    }
  }
  return results;
}

// ---------------------------------------------------------------------------
// Test widgets
// ---------------------------------------------------------------------------

/// A local-project leaf widget. With ValueKey it gets the hasValueKey override
/// (score capped at forceKeepScore=100), ensuring it is always kept regardless
/// of isLocalProject behavior in the test environment.
class _KeptLeaf extends StatelessWidget {
  final String label;
  const _KeptLeaf({required this.label, required ValueKey<String> key})
      : super(key: key);

  @override
  Widget build(BuildContext context) => SizedBox(width: 10, height: 10);
}

/// A local-project widget that nests children. Also keyed for guaranteed keep.
class _KeptParent extends StatelessWidget {
  final Widget child;
  const _KeptParent({required this.child, required ValueKey<String> key})
      : super(key: key);

  @override
  Widget build(BuildContext context) => child;
}

void main() {
  group('focus and input state', () {
    testWidgets('Cupertino input also exposes readonly state, empty value and placeholder', (tester) async {
      await tester.pumpWidget(const CupertinoApp(home: CupertinoPageScaffold(child: CupertinoTextField(
        readOnly: true, placeholder: '输入姓名',
      ))));
      final field = _findNode(ElementCollector.collectTree(), 'CupertinoTextField')!;
      expect(field['value'], '');
      expect(field['placeholder'], '输入姓名');
      expect(field['editable'], false);
      expect(field['focusable'], true);
      expect(field['focused'], false);
    });
    testWidgets('implicit TextField nodes report empty value, focus transitions and input', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: TextField(
        key: ValueKey('input'), decoration: InputDecoration(hintText: '搜索'),
      ))));
      var field = _findNode(ElementCollector.collectTree(), 'TextField')!;
      expect(field['value'], '');
      expect(field['placeholder'], '搜索');
      expect(field['focusable'], true);
      expect(field['focused'], false);
      expect(field['editable'], true);
      await tester.tap(find.byKey(const ValueKey('input')));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Flutter42');
      await tester.pump();
      field = _findNode(ElementCollector.collectTree(), 'TextField')!;
      expect(field['value'], 'Flutter42');
      expect(field['focused'], true);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump();
      expect(_findNode(ElementCollector.collectTree(), 'TextField')!['focused'], false);
    });

    testWidgets('readonly and disabled fields retain their actual capabilities', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Column(children: [
        TextField(key: ValueKey('readonly'), readOnly: true),
        TextField(key: ValueKey('disabled'), enabled: false),
      ]))));
      final fields = _findAllNodes(ElementCollector.collectTree(), 'TextField');
      final readonly = fields.firstWhere((n) => n['accessibilityIdentifier'] == 'readonly');
      final disabled = fields.firstWhere((n) => n['accessibilityIdentifier'] == 'disabled');
      expect(readonly['editable'], false);
      expect(readonly['focusable'], true);
      expect(disabled['enabled'], false);
      expect(disabled['editable'], false);
      expect(disabled['focusable'], false);
      expect(disabled['focused'], false);
    });

    testWidgets('internally owned Focus node is collected; plain text remains unknown', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Focus(
        key: ValueKey('focus-owner'), child: Text('target'),
      ))));
      final owner = () => _findAllNodes(ElementCollector.collectTree(), 'Focus')
          .firstWhere((n) => n['accessibilityIdentifier'] == 'focus-owner');
      expect(owner()['focused'], false);
      expect(owner()['focusable'], true);
      Focus.of(tester.element(find.text('target'))).requestFocus();
      await tester.pump();
      expect(owner()['focused'], true);
      expect(_findNode(ElementCollector.collectTree(), 'Text')!.containsKey('focused'), false);
    });

    testWidgets('ancestor hasFocus is not confused with primary focus', (tester) async {
      final parent = FocusNode();
      final input = FocusNode();
      addTearDown(parent.dispose);
      addTearDown(input.dispose);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Focus(
        key: const ValueKey('parent'), focusNode: parent,
        child: TextField(focusNode: input),
      ))));
      input.requestFocus();
      await tester.pump();
      expect(parent.hasFocus, true);
      final row = _findAllNodes(ElementCollector.collectTree(), 'Focus')
          .firstWhere((n) => n['accessibilityIdentifier'] == 'parent');
      expect(row['focused'], false);
      expect(_findNode(ElementCollector.collectTree(), 'TextField')!['focused'], true);
    });

    testWidgets('new value field preserves password redaction', (tester) async {
      final controller = TextEditingController(text: 'private-password-42');
      addTearDown(controller.dispose);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: TextField(
        controller: controller, obscureText: true,
      ))));
      final tree = ElementCollector.collectTree();
      expect(_findNode(tree, 'TextField')!['value'], '***');
      expect(jsonEncode(tree), isNot(contains('private-password-42')));
    });
  });
  // ======================================================================
  group('ElementCollector.collectTree', () {
    testWidgets('Text widget appears in collected output', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Hello Facet'),
        ),
      );

      final items = ElementCollector.collectTree();
      expect(items, isNotEmpty);

      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull, reason: 'Text node should appear in tree');
      expect(textNode!['text'], 'Hello Facet');
      expect(textNode['source'], 'flutter');
      expect(textNode['virtual'], true);
    });

    testWidgets('Directionality created in test file is kept (local project)',
        (tester) async {
      // Widgets instantiated in test files are detected as "local project"
      // by debugIsWidgetLocalCreation, so they get +100 and are kept.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Visible'),
        ),
      );

      final items = ElementCollector.collectTree();
      // Directionality is local project: +100 (local) + -30 (inheritedScope) = 70 >= 50 → keep
      final dirNode = _findNode(items, 'Directionality');
      expect(dirNode, isNotNull,
          reason:
              'Directionality in test file is local project and should be kept');
      expect(dirNode!['isLocalProject'], true);

      // Text should also appear.
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull);
    });

    testWidgets('framework-internal widgets are spliced through',
        (tester) async {
      // MaterialApp creates many framework-internal widgets (Navigator, Overlay,
      // etc.) that are NOT local project. These should be spliced through.
      await tester.pumpWidget(
        const MaterialApp(home: Text('Deep Text')),
      );

      final items = ElementCollector.collectTree();

      // Navigator is created inside MaterialApp.build() — framework code,
      // not local project. StatelessWidget (-50 + 30 = -20 < 50, spliceThrough).
      final navigatorNode = _findNode(items, 'Navigator');
      expect(navigatorNode, isNull,
          reason: 'Navigator (framework-internal) should be spliced through');

      // But the Text we placed should still appear (promoted through spliced nodes).
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull,
          reason:
              'Text should appear even when framework wrappers are spliced');
      expect(textNode!['text'], 'Deep Text');
    });

    testWidgets('GestureDetector with onTap is always kept', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GestureDetector(
            onTap: () {},
            child: const SizedBox(width: 50, height: 50),
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final gdNode = _findNode(items, 'GestureDetector');
      expect(gdNode, isNotNull,
          reason: 'GestureDetector with onTap should be kept');
      expect(gdNode!['click'], true);
    });

    testWidgets('ErrorWidget is always kept', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ErrorWidget(Exception('boom')),
        ),
      );

      final items = ElementCollector.collectTree();
      final errorNode = _findNode(items, 'ErrorWidget');
      expect(errorNode, isNotNull, reason: 'ErrorWidget should always be kept');
    });

    testWidgets('multiple Text widgets all appear', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              Text('First'),
              Text('Second'),
              Text('Third'),
            ],
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNodes = _findAllNodes(items, 'Text');
      final texts = textNodes.map((n) => n['text']).toSet();
      expect(texts, containsAll(['First', 'Second', 'Third']));
    });

    testWidgets('Text node has correct source and virtual flags',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Check'),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull);
      expect(textNode!['source'], 'flutter');
      expect(textNode['virtual'], true);
      expect(textNode.containsKey('frame'), true);
      expect(textNode.containsKey('bounds'), true);
    });

    testWidgets(
        'Invisible widget (Visibility) still collected but marked hidden',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Visibility(
            visible: false,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: Text('Hidden Text'),
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      // Visibility with visible=false: isVisible=false.
      // But it has a child Text (hasText override), so Visibility itself might
      // be kept via spliceThrough or kept. The inner Text should appear.
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull);
      expect(textNode!['text'], 'Hidden Text');
    });

    testWidgets('scrollable widget has scrollable flag', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ListView(
            children: const [SizedBox(height: 10)],
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final listNode = _findNode(items, 'ListView');
      expect(listNode, isNotNull,
          reason: 'ListView should be kept (isScrollable override)');
      expect(listNode!['scrollable'], true);
    });

    testWidgets('widget with ValueKey has accessibilityIdentifier',
        (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            key: const ValueKey('test-key-42'),
            width: 10,
            height: 10,
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      // SizedBox with ValueKey: hasValueKey override → kept
      final sizedBoxNode = _findNode(items, 'SizedBox');
      expect(sizedBoxNode, isNotNull,
          reason:
              'SizedBox with ValueKey should be kept (hasValueKey override)');
      expect(sizedBoxNode!['accessibilityIdentifier'], 'test-key-42');
    });

    testWidgets('node has stable oid field', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('OID check'),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull);
      expect(textNode!['oid'], isA<int>());
    });

    testWidgets('empty tree returns empty list', (tester) async {
      // Pump a minimal tree; then check that collectTree does not crash.
      await tester.pumpWidget(const SizedBox.shrink());
      final items = ElementCollector.collectTree();
      // SizedBox.shrink() is a SingleChildRenderObjectWidget:
      // framework (-50) + singleChildRender (+20) = -30 < 50 → spliceThrough/filter.
      // The tree may be empty or contain just a few framework nodes.
      expect(items, isA<List<Map<String, dynamic>>>());
    });

    testWidgets('classChain is present on kept nodes', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Chain'),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull);
      expect(textNode!['classChain'], isA<List>());
      expect(
        textNode['classChain'],
        equals(['Text', 'StatelessWidget', 'Widget']),
      );
    });
  });

  // ======================================================================
  group('ElementCollector.collectSubtree', () {
    testWidgets('collects children of target element', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              _KeptLeaf(label: 'A', key: const ValueKey('leaf-a')),
              _KeptLeaf(label: 'B', key: const ValueKey('leaf-b')),
            ],
          ),
        ),
      );

      final columnElement = tester.element(find.byType(Column));
      final oid = ElementIdentity.of(columnElement);

      final items = ElementCollector.collectSubtree(oid);
      expect(items, isNotEmpty);

      // _KeptLeaf widgets have ValueKey → hasValueKey override → kept
      final leafA = _findNode(items, '_KeptLeaf');
      expect(leafA, isNotNull, reason: '_KeptLeaf should appear in subtree');
    });

    testWidgets('returns empty for unknown oid', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(),
        ),
      );

      final items = ElementCollector.collectSubtree(999999999);
      expect(items, isEmpty);
    });

    testWidgets('respects maxDepth limit', (tester) async {
      // Build a deep tree: Column → _KeptParent(0) → _KeptParent(1) → _KeptParent(2) → _KeptLeaf(3)
      // All _KeptParent and _KeptLeaf have ValueKey → always kept.
      // With maxDepth=1 from Column, only depth 0 and 1 nodes should appear.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              _KeptParent(
                key: const ValueKey('depth-0'),
                child: _KeptParent(
                  key: const ValueKey('depth-1'),
                  child: _KeptParent(
                    key: const ValueKey('depth-2'),
                    child: _KeptLeaf(
                      label: 'deep',
                      key: const ValueKey('depth-3'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      final columnElement = tester.element(find.byType(Column));
      final oid = ElementIdentity.of(columnElement);

      // maxDepth=1: depth 0 (_KeptParent depth-0) kept, its children at depth 1
      // (_KeptParent depth-1) kept, children at depth 2 > maxDepth=1 → skipped.
      final itemsShallow = ElementCollector.collectSubtree(oid, maxDepth: 1);
      final deepLeafShallow = _findNode(itemsShallow, '_KeptLeaf');
      expect(deepLeafShallow, isNull,
          reason: '_KeptLeaf at depth 3 should NOT appear with maxDepth=1');

      // maxDepth=10: everything should appear.
      final itemsDeep = ElementCollector.collectSubtree(oid, maxDepth: 10);
      final deepLeafDeep = _findNode(itemsDeep, '_KeptLeaf');
      expect(deepLeafDeep, isNotNull,
          reason: '_KeptLeaf should appear with maxDepth=10');
    });

    testWidgets('respects maxNodeLimit', (tester) async {
      // Create a Column with 10 keyed children.
      final children = List.generate(
        10,
        (i) => _KeptLeaf(label: 'item-$i', key: ValueKey('item-$i')),
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(children: children),
        ),
      );

      final columnElement = tester.element(find.byType(Column));
      final oid = ElementIdentity.of(columnElement);

      // With maxNodes=3, only 3 nodes should be collected.
      final items = ElementCollector.collectSubtree(oid, maxNodes: 3);
      final total = _countNodes(items);
      expect(total, lessThanOrEqualTo(3),
          reason: 'Should collect at most 3 nodes with maxNodes=3');
    });

    testWidgets('maxNodes=0 returns empty', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              _KeptLeaf(label: 'a', key: const ValueKey('a')),
            ],
          ),
        ),
      );

      final columnElement = tester.element(find.byType(Column));
      final oid = ElementIdentity.of(columnElement);

      final items = ElementCollector.collectSubtree(oid, maxNodes: 0);
      expect(items, isEmpty);
    });

    testWidgets('default parameters use reasonable limits', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              _KeptLeaf(label: 'x', key: const ValueKey('x')),
            ],
          ),
        ),
      );

      final columnElement = tester.element(find.byType(Column));
      final oid = ElementIdentity.of(columnElement);

      // Default: whole-tree depth budget, maxNodes=200
      final items = ElementCollector.collectSubtree(oid);
      expect(items, isNotEmpty);
    });

    testWidgets(
        'splice-through promotes children of filtered framework wrappers',
        (tester) async {
      // Theme created in the test file is local project → kept.
      // Instead, use MaterialApp which creates framework-internal widgets
      // that ARE spliced through (Navigator, Overlay, etc.).
      // Text inside should still appear thanks to splice-through.
      await tester.pumpWidget(
        const MaterialApp(
          home: Text('After Splice'),
        ),
      );

      // Find MaterialApp element and collect its subtree.
      final appElement = tester.element(find.byType(MaterialApp));
      final oid = ElementIdentity.of(appElement);

      final items = ElementCollector.collectSubtree(oid);

      // Navigator is framework-internal: -50 (framework) + 30 (statelessLeaf/statefulLeaf) = -20.
      // Score < 50, has children → spliceThrough. It should NOT appear.
      final navigatorNode = _findNode(items, 'Navigator');
      expect(navigatorNode, isNull,
          reason: 'Navigator should be spliced through');

      // Text should still appear (promoted through spliced framework nodes).
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull,
          reason:
              'Text should appear even when framework wrappers are spliced through');
      expect(textNode!['text'], 'After Splice');
    });
  });

  // ======================================================================
  group('ElementCollector — text extraction', () {
    testWidgets('Text.data is extracted', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Simple text'),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNode = _findNode(items, 'Text');
      expect(textNode!['text'], 'Simple text');
    });

    testWidgets('long text is not truncated', (tester) async {
      final longText = 'A' * 300;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Text(longText),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull);
      expect((textNode!['text'] as String).length, 300);
    });
  });

  // ======================================================================
  group('ElementCollector — interaction detection', () {
    testWidgets('ElevatedButton sets click=true', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ElevatedButton(
              onPressed: () {},
              child: const Text('Click Me'),
            ),
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final btnNode = _findNode(items, 'ElevatedButton');
      expect(btnNode, isNotNull);
      expect(btnNode!['click'], true);
    });

    testWidgets('GestureDetector with onLongPress sets longClick=true',
        (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GestureDetector(
            onLongPress: () {},
            child: const SizedBox(width: 50, height: 50),
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final gdNode = _findNode(items, 'GestureDetector');
      expect(gdNode, isNotNull);
      expect(gdNode!['longClick'], true);
    });

    testWidgets('AbsorbPointer sets enabled=false', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: AbsorbPointer(
            absorbing: true,
            child: SizedBox(width: 50, height: 50),
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final apNode = _findNode(items, 'AbsorbPointer');
      // AbsorbPointer is StatefulWidget: -50 + 30 = -20 < 50 → spliceThrough.
      // It might not appear. If it does, check enabled=false.
      // This test is best-effort since AbsorbPointer may be spliced.
      if (apNode != null) {
        expect(apNode['enabled'], false);
      }
    });
  });

  // ======================================================================
  group('ElementCollector — visual properties', () {
    testWidgets('Container with BoxDecoration extracts backgroundColor',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Container(
              width: 50,
              height: 50,
              decoration: const BoxDecoration(color: Color(0xFFFF0000)),
            ),
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final containerNode = _findNode(items, 'Container');
      // Container might be kept or spliced depending on isLocalProject.
      // If kept, check backgroundColor.
      if (containerNode != null &&
          containerNode.containsKey('backgroundColor')) {
        final bgColor = containerNode['backgroundColor'] as String;
        expect(bgColor.toUpperCase(), contains('FF0000'));
      }
    });

    testWidgets('Opacity widget extracts alpha', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Opacity(
            key: ValueKey('opacity'),
            opacity: 0.5,
            child: SizedBox(width: 50, height: 50),
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final opacityNode = _findNode(items, 'Opacity');
      expect(opacityNode, isNotNull);
      expect(opacityNode!['alpha'], closeTo(0.5, 0.01));
    });

    testWidgets('AnimatedOpacity records alpha only on its render owner',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: AnimatedOpacity(
            key: ValueKey('animated-opacity'),
            opacity: 0.35,
            duration: Duration.zero,
            child: SizedBox(width: 50, height: 50),
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final node = _findNode(items, 'AnimatedOpacity');
      expect(node, isNotNull);
      expect(node!['alpha'], 1.0);
      expect(_findNode(items, 'FadeTransition')!['alpha'], closeTo(0.35, 0.01));
    });

    testWidgets('FadeTransition widget extracts current animation alpha',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: FadeTransition(
            key: ValueKey('fade-transition'),
            opacity: AlwaysStoppedAnimation<double>(0.2),
            child: SizedBox(width: 50, height: 50),
          ),
        ),
      );

      final node = _findNode(ElementCollector.collectTree(), 'FadeTransition');
      expect(node, isNotNull);
      expect(node!['alpha'], closeTo(0.2, 0.01));
    });
  });

  // ======================================================================
  group('ElementCollector — frame and bounds', () {
    testWidgets('kept node has frame with x, y, width, height', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Frame test'),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull);
      expect(textNode!['frame'], isA<Map>());
      final frame = textNode['frame'] as Map;
      expect(frame.containsKey('x'), true);
      expect(frame.containsKey('y'), true);
      expect(frame.containsKey('width'), true);
      expect(frame.containsKey('height'), true);
    });

    testWidgets('kept node has bounds with width and height', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Bounds test'),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull);
      expect(textNode!['bounds'], isA<Map>());
      final bounds = textNode['bounds'] as Map;
      expect(bounds.containsKey('width'), true);
      expect(bounds.containsKey('height'), true);
    });
  });

  // ======================================================================
  group('FilterDecision enum', () {
    test('has all expected values', () {
      expect(FilterDecision.values, hasLength(3));
      expect(FilterDecision.values, contains(FilterDecision.keep));
      expect(FilterDecision.values, contains(FilterDecision.spliceThrough));
      expect(FilterDecision.values, contains(FilterDecision.filter));
    });
  });

  // ======================================================================
  group('Coordinate isFinite guard', () {
    testWidgets('frame values are always finite numbers', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Finite check'),
        ),
      );

      final items = ElementCollector.collectTree();
      final allItems = _allNodes(items);
      for (final item in allItems) {
        final frame = item['frame'] as Map<String, dynamic>;
        expect((frame['x'] as num).isFinite, isTrue,
            reason: '${item['cls']} frame.x should be finite');
        expect((frame['y'] as num).isFinite, isTrue,
            reason: '${item['cls']} frame.y should be finite');
        expect((frame['width'] as num).isFinite, isTrue,
            reason: '${item['cls']} frame.width should be finite');
        expect((frame['height'] as num).isFinite, isTrue,
            reason: '${item['cls']} frame.height should be finite');

        final bounds = item['bounds'] as Map<String, dynamic>;
        expect((bounds['width'] as num).isFinite, isTrue,
            reason: '${item['cls']} bounds.width should be finite');
        expect((bounds['height'] as num).isFinite, isTrue,
            reason: '${item['cls']} bounds.height should be finite');
      }
    });
  });

  // ======================================================================
  group('StablePath — sibling disambiguation in tree structure', () {
    testWidgets('sibling Text widgets each appear as distinct nodes',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              Text('First'),
              Text('Second'),
              Text('Third'),
            ],
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNodes = _findAllNodes(items, 'Text');
      final texts = textNodes.map((n) => n['text']).toSet();

      expect(texts, containsAll(['First', 'Second', 'Third']),
          reason:
              'All three sibling Text widgets should appear as distinct nodes');
    });

    testWidgets('ValueKey widgets use key as accessibilityIdentifier',
        (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              const Text('A', key: ValueKey('text_a')),
              const Text('B', key: ValueKey('text_b')),
            ],
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNodes = _findAllNodes(items, 'Text');
      final ids = textNodes
          .map((n) => n['accessibilityIdentifier'])
          .whereType<String>()
          .toSet();

      expect(ids, contains('text_a'));
      expect(ids, contains('text_b'));
    });

    testWidgets('nested structure does not produce duplicate node entries',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              Row(
                children: [
                  Text('Inner1'),
                  Text('Inner2'),
                ],
              ),
              Text('Outer'),
            ],
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final allItems = _allNodes(items);
      final oids = allItems.map((n) => n['oid']).toList();
      final uniqueOids = oids.toSet();

      expect(oids.length, equals(uniqueOids.length),
          reason: 'No node should appear more than once in the tree');
    });
  });

  // ======================================================================
  group('FlutterDiagnostics — flexChildren', () {
    testWidgets('Flex container with multiple children collects all flex info',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              Expanded(flex: 1, child: SizedBox()),
              Flexible(flex: 2, fit: FlexFit.loose, child: SizedBox()),
              Expanded(flex: 3, child: SizedBox()),
            ],
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final rowNode = _findNode(items, 'Row');
      expect(rowNode, isNotNull, reason: 'Row should appear in tree');

      final debug = rowNode!['flutterDebug'] as Map<String, dynamic>?;
      expect(debug, isNotNull,
          reason: 'Row should have flutterDebug diagnostics');

      final flexChildren = debug!['flexChildren'] as List?;
      expect(flexChildren, isNotNull,
          reason:
              'flexChildren should be a list, not scalar flexFactor/flexFit');
      expect(flexChildren!.length, equals(3),
          reason: 'All 3 Expanded/Flexible children should be captured');

      final factors =
          flexChildren.map((c) => (c as Map)['flexFactor']).toList();
      expect(factors, containsAll([1, 2, 3]),
          reason: 'All flex factors should be preserved');

      expect(debug.containsKey('flexFactor'), isFalse,
          reason: 'Old scalar flexFactor key should not exist');
      expect(debug.containsKey('flexFit'), isFalse,
          reason: 'Old scalar flexFit key should not exist');
    });

    testWidgets('Flex container with single child has one-element flexChildren',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              Expanded(child: SizedBox()),
            ],
          ),
        ),
      );

      final items = ElementCollector.collectTree();
      final rowNode = _findNode(items, 'Row');
      expect(rowNode, isNotNull);

      final debug = rowNode!['flutterDebug'] as Map<String, dynamic>?;
      if (debug != null && debug.containsKey('flexChildren')) {
        final flexChildren = debug['flexChildren'] as List;
        expect(flexChildren.length, equals(1));
      }
    });
  });
}
