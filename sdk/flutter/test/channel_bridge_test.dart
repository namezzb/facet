import 'dart:async';

import 'package:facet_flutter/facet_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facet_flutter/src/channel_bridge.dart';
import 'package:flutter/widgets.dart';

const _channelName = 'com.facet.flutter';
const _codec = StandardMethodCodec();

Future<ByteData?> _dispatchPlatformCall(MethodCall call) {
  final completer = Completer<ByteData?>();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
    _channelName,
    _codec.encodeMethodCall(call),
    completer.complete,
  );
  return completer.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(ChannelBridge.unregister);

  testWidgets('capture returns the engine epoch and node queries reject a stale epoch', (tester) async {
    ChannelBridge.register();
    await tester.pumpWidget(const Directionality(textDirection: TextDirection.ltr, child: Text('owner')));
    final response = await _dispatchPlatformCall(const MethodCall('collectTree'));
    final captured = _codec.decodeEnvelope(response!) as Map;
    expect(captured['views'], isNotEmpty);
    final point = tester.getCenter(find.text('owner'));
    final stale = await _dispatchPlatformCall(MethodCall('hitTest', {'epoch': 'retired-engine', 'viewId': tester.view.viewId, 'x': point.dx, 'y': point.dy}));
    expect(() => _codec.decodeEnvelope(stale!), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'STALE_ENGINE_EPOCH')));
    final fresh = await _dispatchPlatformCall(MethodCall('hitTest', {'epoch': captured['epoch'], 'viewId': tester.view.viewId, 'x': point.dx, 'y': point.dy}));
    expect((_codec.decodeEnvelope(fresh!) as Map)['epoch'], captured['epoch']);
  });

  test('map-based methods reject null arguments explicitly', () async {
    ChannelBridge.register();

    final response = await _dispatchPlatformCall(const MethodCall('detail'));

    expect(response, isNotNull);
    expect(
      () => _codec.decodeEnvelope(response!),
      throwsA(
        isA<PlatformException>()
            .having((error) => error.code, 'code', 'INVALID_ARGUMENTS')
            .having(
              (error) => error.message,
              'message',
              'detail requires map arguments',
            ),
      ),
    );
  });

  test('unregister removes the method call handler', () async {
    ChannelBridge.register();
    final registeredResponse = await _dispatchPlatformCall(
      const MethodCall('getInspectorCapabilities'),
    );
    expect(registeredResponse, isNotNull);
    expect(_codec.decodeEnvelope(registeredResponse!), isA<Map>());

    ChannelBridge.unregister();
    final unregisteredResponse = await _dispatchPlatformCall(
      const MethodCall('getInspectorCapabilities'),
    );
    expect(unregisteredResponse, isNull);
  });

  test('FacetFlutter.dispose unregisters the method call handler', () async {
    FacetFlutter.init();
    expect(
      await _dispatchPlatformCall(
        const MethodCall('getInspectorCapabilities'),
      ),
      isNotNull,
    );

    FacetFlutter.dispose();

    expect(
      await _dispatchPlatformCall(
        const MethodCall('getInspectorCapabilities'),
      ),
      isNull,
    );
  });
}
