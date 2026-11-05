import 'package:facet_flutter/src/element_identity.dart';
import 'package:facet_flutter/src/detail_inspector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('detail frame uses view logical coordinates at non-unit DPR', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetDevicePixelRatio);
    const key = ValueKey('positioned-detail');
    await tester.pumpWidget(
      View(
        view: tester.view,
        child: const Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: EdgeInsets.only(left: 14, top: 23),
              child: SizedBox(key: key, width: 40, height: 30),
            ),
          ),
        ),
      ),
      wrapWithView: false,
    );
    final detail = DetailInspector.inspect(
      ElementIdentity.of(tester.element(find.byKey(key))),
    );
    expect(detail!['frame'], {
      'x': 14.0,
      'y': 23.0,
      'width': 40.0,
      'height': 30.0,
    });
  });

  testWidgets('detail omits the duplicate widgetLibrary field', (tester) async {
    const key = ValueKey('detail-target');
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Text('target', key: key),
      ),
    );

    final element = tester.element(find.byKey(key));
    final detail = DetailInspector.inspect(ElementIdentity.of(element));

    expect(detail, isNotNull);
    expect(detail!['widgetType'], 'Text');
    expect(detail.containsKey('widgetLibrary'), isFalse);
  });
}
