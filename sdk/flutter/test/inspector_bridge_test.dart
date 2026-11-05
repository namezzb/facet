import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facet_flutter/src/inspector_bridge.dart';

void main() {
  group('isFrameworkOrPackagePath', () {
    test('detects Flutter SDK paths', () {
      expect(
        InspectorBridge.isFrameworkOrPackagePath(
          'file:///opt/homebrew/Caskroom/flutter/3.44.1/flutter/packages/flutter/lib/src/widgets/framework.dart',
        ),
        isTrue,
      );
    });

    test('detects Flutter SDK paths without file:// prefix', () {
      expect(
        InspectorBridge.isFrameworkOrPackagePath(
          '/opt/homebrew/Caskroom/flutter/3.44.1/flutter/packages/flutter/lib/src/material/app_bar.dart',
        ),
        isTrue,
      );
    });

    test('detects flutter_localizations package', () {
      expect(
        InspectorBridge.isFrameworkOrPackagePath(
          '/opt/homebrew/flutter/packages/flutter_localizations/lib/src/l10n.dart',
        ),
        isTrue,
      );
    });

    test('detects flutter_test package', () {
      expect(
        InspectorBridge.isFrameworkOrPackagePath(
          '/opt/homebrew/flutter/packages/flutter_test/lib/src/binding.dart',
        ),
        isTrue,
      );
    });

    test('detects pub cache hosted packages', () {
      expect(
        InspectorBridge.isFrameworkOrPackagePath(
          '/Users/user/.pub-cache/hosted/pub.dev/provider-6.0.5/lib/src/provider.dart',
        ),
        isTrue,
      );
    });

    test('detects legacy pub.dartlang.org paths', () {
      expect(
        InspectorBridge.isFrameworkOrPackagePath(
          '/Users/user/.pub-cache/hosted/pub.dartlang.org/http-0.13.5/lib/http.dart',
        ),
        isTrue,
      );
    });

    test('detects .dart_tool paths', () {
      expect(
        InspectorBridge.isFrameworkOrPackagePath(
          '/Users/user/project/.dart_tool/flutter_build/lib/generated.dart',
        ),
        isTrue,
      );
    });

    test('rejects user project paths', () {
      expect(
        InspectorBridge.isFrameworkOrPackagePath(
          '/Users/user/projects/my_app/lib/main.dart',
        ),
        isFalse,
      );
    });

    test('rejects user project paths with file:// prefix', () {
      expect(
        InspectorBridge.isFrameworkOrPackagePath(
          'file:///Users/user/projects/my_app/lib/pages/home.dart',
        ),
        isFalse,
      );
    });

    test('rejects demo app paths', () {
      expect(
        InspectorBridge.isFrameworkOrPackagePath(
          '/Users/zzb/AndroidStudioProjects/facet2/demos/flutter_module/lib/main.dart',
        ),
        isFalse,
      );
    });
  });

  group('getCreationLocation', () {
    testWidgets('returns location for a widget with creation tracking', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Location test'),
        ),
      );

      final textElement = tester.element(find.byType(Text));
      final location = InspectorBridge.getCreationLocation(textElement);

      if (InspectorBridge.isCreationTrackingAvailable) {
        expect(location, isNotNull);
        expect(location!['file'], isA<String>());
        expect(location['line'], isA<int>());
        expect(location['column'], isA<int>());
      }
    });

    testWidgets('file path in location is a valid path string', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('File path check'),
        ),
      );

      final textElement = tester.element(find.byType(Text));
      final location = InspectorBridge.getCreationLocation(textElement);

      if (location != null && location['file'] != null) {
        final file = location['file'] as String;
        expect(file, isNotEmpty);
        expect(file.contains('.dart'), isTrue,
            reason: 'Creation location should point to a .dart file');
      }
    });
  });

  group('isCreatedByLocalProject', () {
    testWidgets('widget defined in test file is local project', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Text('Local widget'),
        ),
      );

      final textElement = tester.element(find.byType(Text));
      final isLocal = InspectorBridge.isCreatedByLocalProject(textElement);
      expect(isLocal, isTrue,
          reason: 'Text instantiated in test file should be local project');
    });

    testWidgets('framework-internal widgets created by MaterialApp are not local', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: SizedBox()),
      );

      final navigatorElement = tester.element(find.byType(Navigator));
      final isLocal = InspectorBridge.isCreatedByLocalProject(navigatorElement);
      expect(isLocal, isFalse,
          reason: 'Navigator created by MaterialApp should NOT be local project');
    });
  });

  group('setupPubRootDirectories', () {
    testWidgets('does not crash when called before widget tree exists', (tester) async {
      InspectorBridge.setupPubRootDirectories();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets('executes without error when widget tree is available', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Text('Hello')),
      );
      InspectorBridge.setupPubRootDirectories();
      await tester.pump();
    });
  });
}
