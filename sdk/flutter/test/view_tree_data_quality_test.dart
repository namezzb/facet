import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facet_flutter/src/element_collector.dart';
import 'package:facet_flutter/src/inspector_bridge.dart';
import 'package:facet_flutter/src/node_scorer.dart';
import 'package:facet_flutter/src/node_signals.dart';
import 'package:facet_flutter/src/widget_role.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

Map<String, dynamic>? _findNode(
  List<Map<String, dynamic>> items,
  String cls,
) {
  for (final item in items) {
    if (item['cls'] == cls) return item;
    final subitems = item['subitems'];
    if (subitems is List) {
      final found = _findNode(subitems.cast<Map<String, dynamic>>(), cls);
      if (found != null) return found;
    }
  }
  return null;
}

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
// Test app: mirrors the real demo's structure with AppBar + NavigationBar
// ---------------------------------------------------------------------------

class _TestApp extends StatefulWidget {
  const _TestApp();

  @override
  State<_TestApp> createState() => _TestAppState();
}

class _TestAppState extends State<_TestApp> {
  int _selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(
          title: const Text('Test App'),
          actions: [
            IconButton(
              icon: const Icon(Icons.search),
              onPressed: () {},
            ),
          ],
        ),
        body: IndexedStack(
          index: _selectedIndex,
          children: [
            _HomePage(),
            _SettingsPage(),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _selectedIndex,
          onDestinationSelected: (i) => setState(() => _selectedIndex = i),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.home),
              label: 'Home',
            ),
            NavigationDestination(
              icon: Icon(Icons.settings),
              label: 'Settings',
            ),
          ],
        ),
      ),
    );
  }
}

class _HomePage extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text(
                  'Welcome',
                  key: const ValueKey('welcome_text'),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                ElevatedButton(
                  key: const ValueKey('action_button'),
                  onPressed: () {},
                  child: const Text('Do Something'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SettingsPage extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return const Center(child: Text('Settings'));
  }
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('View-tree data quality — AppBar', () {
    testWidgets('AppBar appears in tree with correct info', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();

      final appBarNode = _findNode(items, 'AppBar');
      expect(appBarNode, isNotNull, reason: 'AppBar should appear in the tree');
      expect(appBarNode!['cls'], 'AppBar');

      final titleTextNodes = _findAllNodes(items, 'Text');
      final titleNode = titleTextNodes.where((n) => n['text'] == 'Test App').toList();
      expect(titleNode, isNotEmpty,
          reason: 'AppBar title text "Test App" should appear in tree');
    });

    testWidgets('AppBar title and action button content appear in tree', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final textNodes = _findAllNodes(items, 'Text');
      final texts = textNodes.map((n) => n['text']).whereType<String>().toSet();
      expect(texts, contains('Test App'),
          reason: 'AppBar title should appear in tree');

      final iconBtnNode = _findNode(items, 'IconButton');
      expect(iconBtnNode, isNotNull,
          reason: 'AppBar action IconButton should appear in tree');
      expect(iconBtnNode!['click'], isTrue);
    });

    testWidgets('ParentDataWidgets from framework score below threshold', (tester) async {
      // ParentDataWidgets with isLocalProject=false get:
      //   -50 (not local) + (-10) (parentData role) = -60 < 50 → filtered/spliced.
      // In the test env, widgets created in test code are isLocalProject=true,
      // so this tests the scoring formula directly via NodeScorer.
      final scorer = NodeScorer();
      final frameworkParentDataSignals = NodeSignals(
        isLocalProject: false,
        widgetRole: WidgetRole.parentData,
        hasRenderObject: false,
        isRepaintBoundary: false,
        hasSize: false,
        size: null,
        hasSemantics: false,
        semanticsLabel: null,
        hasClickHandler: false,
        hasLongClickHandler: false,
        hasText: false,
        hasValueKey: false,
        isScrollable: false,
        hasError: false,
        hasChildren: true,
        isVisible: true,
      );

      final score = scorer.calculateScore(frameworkParentDataSignals);
      expect(score, lessThan(NodeScorer.keepThreshold),
          reason: 'Framework ParentDataWidget should score below keep threshold');

      final decision = scorer.makeDecision(score, frameworkParentDataSignals);
      expect(decision, FilterDecision.spliceThrough,
          reason: 'Framework ParentDataWidget with children should splice through');
    });
  });

  group('View-tree data quality — NavigationBar', () {
    testWidgets('NavigationBar appears in tree', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();

      final navBarNode = _findNode(items, 'NavigationBar');
      expect(navBarNode, isNotNull,
          reason: 'NavigationBar should appear in the tree');
    });

    testWidgets('NavigationDestination labels appear as Text nodes', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final textNodes = _findAllNodes(items, 'Text');
      final labels = textNodes.map((n) => n['text']).whereType<String>().toSet();

      expect(labels, contains('Home'),
          reason: 'Navigation "Home" label should appear in tree');
      expect(labels, contains('Settings'),
          reason: 'Navigation "Settings" label should appear in tree');
    });
  });

  group('View-tree data quality — isLocalProject correctness', () {
    testWidgets('user-defined widgets have isLocalProject=true', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();

      final testAppNode = _findNode(items, '_TestApp');
      if (testAppNode != null) {
        expect(testAppNode['isLocalProject'], isTrue,
            reason: '_TestApp (defined in test file) should be local project');
      }

      final homePageNode = _findNode(items, '_HomePage');
      if (homePageNode != null) {
        expect(homePageNode['isLocalProject'], isTrue,
            reason: '_HomePage (defined in test file) should be local project');
      }
    });

    testWidgets('framework widgets created by MaterialApp have isLocalProject=false', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final all = _allNodes(items);

      final frameworkWidgets = all.where((n) {
        final cls = n['cls'] as String?;
        return cls == 'Navigator' ||
            cls == 'Overlay' ||
            cls == '_FocusMarker' ||
            cls == '_ModalScopeStatus';
      }).toList();

      for (final node in frameworkWidgets) {
        expect(node['isLocalProject'], isFalse,
            reason: '${node['cls']} is framework-internal, should have isLocalProject=false');
      }
    });

    testWidgets('no node has isLocalProject=true with SDK creationLocation path', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final all = _allNodes(items);

      for (final node in all) {
        final location = node['creationLocation'];
        if (location is Map && location['file'] != null) {
          final file = location['file'] as String;
          if (InspectorBridge.isFrameworkOrPackagePath(file)) {
            expect(node['isLocalProject'], isFalse,
                reason: '${node['cls']} has SDK path "$file" but isLocalProject=true');
          }
        }
      }
    });
  });

  group('View-tree data quality — creationLocation correctness', () {
    testWidgets('user widgets have creationLocation pointing to test file', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Location check'),
        ),
      );

      final items = ElementCollector.collectTree();
      final textNode = _findNode(items, 'Text');
      expect(textNode, isNotNull);

      final location = textNode!['creationLocation'];
      if (location != null) {
        final file = location['file'] as String?;
        expect(file, isNotNull);
        expect(
          InspectorBridge.isFrameworkOrPackagePath(file!),
          isFalse,
          reason: 'Text instantiated in test should have a user-project path, '
              'not an SDK path. Got: $file',
        );
        expect(file.contains('.dart'), isTrue);
      }
    });

    testWidgets('creationLocation for framework widget inside MaterialApp points to SDK', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Text('Deep')));
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final all = _allNodes(items);

      final frameworkNodes = all.where((n) {
        final cls = n['cls'] as String?;
        return cls != null && (cls == 'Theme' || cls == 'AnimatedTheme');
      });

      for (final node in frameworkNodes) {
        final location = node['creationLocation'];
        if (location != null && location['file'] != null) {
          final file = location['file'] as String;
          expect(
            InspectorBridge.isFrameworkOrPackagePath(file),
            isTrue,
            reason: '${node['cls']} is a framework widget, its creationLocation '
                'should point to Flutter SDK. Got: $file',
          );
        }
      }
    });
  });

  group('View-tree data quality — rich node information', () {
    testWidgets('ElevatedButton has click=true and text content', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final btnNode = _findNode(items, 'ElevatedButton');
      expect(btnNode, isNotNull, reason: 'ElevatedButton should appear in tree');
      expect(btnNode!['click'], isTrue,
          reason: 'ElevatedButton with onPressed should have click=true');
    });

    testWidgets('Text nodes contain the actual text content', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final textNodes = _findAllNodes(items, 'Text');
      final texts = textNodes
          .map((n) => n['text'])
          .whereType<String>()
          .toSet();

      expect(texts, contains('Test App'));
      expect(texts, contains('Welcome'));
      expect(texts, contains('Do Something'));
    });

    testWidgets('nodes with ValueKey have accessibilityIdentifier', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final all = _allNodes(items);

      final keyedNodes = all.where((n) =>
          n.containsKey('accessibilityIdentifier') &&
          n['accessibilityIdentifier'] != null);

      final keys = keyedNodes.map((n) => n['accessibilityIdentifier']).toSet();
      expect(keys, contains('welcome_text'));
      expect(keys, contains('action_button'));
    });

    testWidgets('ListView has scrollable=true', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final listNode = _findNode(items, 'ListView');
      expect(listNode, isNotNull, reason: 'ListView should appear in tree');
      expect(listNode!['scrollable'], isTrue);
    });

    testWidgets('kept nodes have frame with positive dimensions', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final all = _allNodes(items);

      int nodesWithFrame = 0;
      for (final node in all) {
        final frame = node['frame'];
        if (frame is Map) {
          nodesWithFrame++;
          expect(frame.containsKey('width'), isTrue);
          expect(frame.containsKey('height'), isTrue);
        }
      }
      expect(nodesWithFrame, greaterThan(0),
          reason: 'At least some nodes should have frame data');
    });

    testWidgets('kept nodes have classChain', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final all = _allNodes(items);

      for (final node in all) {
        expect(node.containsKey('classChain'), isTrue,
            reason: '${node['cls']} should have classChain');
        final chain = node['classChain'] as List;
        expect(chain, isNotEmpty);
        expect(chain.first, node['cls']);
      }
    });

    testWidgets('all nodes have source=flutter and virtual=true', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final all = _allNodes(items);

      for (final node in all) {
        expect(node['source'], 'flutter',
            reason: '${node['cls']} should have source=flutter');
        expect(node['virtual'], true,
            reason: '${node['cls']} should have virtual=true');
      }
    });
  });

  group('View-tree data quality — ParentDataWidget scoring fix', () {
    testWidgets('ParentDataWidget does not get RenderObject size bonus', (tester) async {
      // The fix: ParentDataWidgets (LayoutId, Expanded, Flexible) don't own
      // their RenderObject — findRenderObject() returns a descendant's RO.
      // The scorer should NOT credit them for the descendant's size.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomMultiChildLayout(
            delegate: _TestLayoutDelegate(),
            children: [
              LayoutId(
                id: 'header',
                child: const SizedBox(width: 100, height: 50),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scorer = NodeScorer();
      final layoutIdElement = tester.element(find.byType(LayoutId));
      final signals = scorer.collectSignals(layoutIdElement);

      expect(signals.widgetRole, WidgetRole.parentData);
      expect(signals.hasSize, isFalse,
          reason: 'ParentDataWidget should NOT report hasSize (does not own RenderObject)');
      expect(signals.isRepaintBoundary, isFalse,
          reason: 'ParentDataWidget should NOT report repaintBoundary');
      expect(signals.hasRenderObject, isFalse,
          reason: 'ParentDataWidget should NOT report hasRenderObject');
    });

    testWidgets('children of LayoutId are promoted via splice-through', (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomMultiChildLayout(
            delegate: _TestLayoutDelegate(),
            children: [
              LayoutId(
                id: 'header',
                child: const Text('Header'),
              ),
              LayoutId(
                id: 'body',
                child: const Text('Body'),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final textNodes = _findAllNodes(items, 'Text');
      final texts = textNodes.map((n) => n['text']).whereType<String>().toSet();
      expect(texts, contains('Header'),
          reason: 'Text inside LayoutId should appear via splice-through');
      expect(texts, contains('Body'),
          reason: 'Text inside LayoutId should appear via splice-through');
    });

    testWidgets('Expanded does not get RenderObject size bonus', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              Expanded(child: SizedBox(width: 100, height: 50)),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scorer = NodeScorer();
      final expandedElement = tester.element(find.byType(Expanded));
      final signals = scorer.collectSignals(expandedElement);

      expect(signals.widgetRole, WidgetRole.parentData);
      expect(signals.hasSize, isFalse,
          reason: 'Expanded should NOT report hasSize');
      expect(signals.hasRenderObject, isFalse,
          reason: 'Expanded should NOT report hasRenderObject');
    });

    testWidgets('children of Flexible still appear in tree', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              Flexible(child: Text('Flex A')),
              Flexible(child: Text('Flex B')),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final textNodes = _findAllNodes(items, 'Text');
      final texts = textNodes.map((n) => n['text']).whereType<String>().toSet();
      expect(texts, contains('Flex A'));
      expect(texts, contains('Flex B'));
    });
  });

  group('View-tree data quality — no empty/broken nodes', () {
    testWidgets('every node has a non-empty cls field', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final all = _allNodes(items);

      for (final node in all) {
        expect(node['cls'], isA<String>());
        expect((node['cls'] as String).isNotEmpty, isTrue,
            reason: 'cls should never be empty');
      }
    });

    testWidgets('every node has an oid', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final all = _allNodes(items);

      for (final node in all) {
        expect(node['oid'], isA<int>());
      }
    });

    testWidgets('tree has reasonable depth and node count', (tester) async {
      await tester.pumpWidget(const _TestApp());
      await tester.pumpAndSettle();

      final items = ElementCollector.collectTree();
      final all = _allNodes(items);

      expect(all.length, greaterThan(5),
          reason: 'A MaterialApp with content should produce a meaningful tree');
      expect(all.length, lessThan(500),
          reason: 'Tree should be filtered to a manageable size, not raw element dump');
    });
  });
}

// ---------------------------------------------------------------------------
// Helper delegate for CustomMultiChildLayout tests
// ---------------------------------------------------------------------------

class _TestLayoutDelegate extends MultiChildLayoutDelegate {
  @override
  void performLayout(Size size) {
    if (hasChild('header')) {
      layoutChild('header', BoxConstraints.loose(size));
      positionChild('header', Offset.zero);
    }
    if (hasChild('body')) {
      layoutChild('body', BoxConstraints.loose(size));
      positionChild('body', const Offset(0, 50));
    }
  }

  @override
  bool shouldRelayout(covariant MultiChildLayoutDelegate oldDelegate) => false;
}
