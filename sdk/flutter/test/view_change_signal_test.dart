import 'package:facet_flutter/src/view_change_signal.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// planning/335 —— Flutter 侧界面变化信号：节流与「只听语义树」。
void main() {
  late int sent;

  setUp(() {
    ViewChangeSignal.resetForTest();
    sent = 0;
    ViewChangeSignal.sendOverride = () => sent++;
  });
  tearDown(ViewChangeSignal.resetForTest);

  group('节流：首沿立即发，窗口内合并成一条尾沿', () {
    test('第一次立即发', () {
      ViewChangeSignal.onSemanticsUpdate();
      expect(sent, 1);
    });

    testWidgets('窗口内的后续变化合并成一条尾沿', (tester) async {
      var t = DateTime(2026, 9, 23, 10);
      ViewChangeSignal.now = () => t;
      ViewChangeSignal.onSemanticsUpdate();
      t = t.add(const Duration(milliseconds: 30));
      ViewChangeSignal.onSemanticsUpdate();
      ViewChangeSignal.onSemanticsUpdate();
      expect(sent, 1);
      await tester.pump(const Duration(milliseconds: 80));
      expect(sent, 2);
    });
  });

  testWidgets('文本变化引起语义树更新 → 发信号；纯动画重绘不发', (tester) async {
    final handle = tester.ensureSemantics();
    ViewChangeSignal.install(const MethodChannel('com.facet.flutter.test'));

    final label = ValueNotifier<String>('before');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          ValueListenableBuilder<String>(valueListenable: label, builder: (_, v, __) => Text(v)),
          // 转圈：每帧重绘，但语义不变
          const SizedBox(width: 20, height: 20, child: CircularProgressIndicator()),
        ]),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 200));
    final baseline = sent;

    // 只有动画在跑：多个帧，语义不变，不应该发
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(sent, baseline);

    // 文本变了：语义树更新，应该发
    label.value = 'after';
    // pump(d) 是「先推进时间、再跑这一帧」；尾沿计时器在这一帧的语义刷新里才创建，
    // 所以要再推一次时间它才会触发（生产环境里计时器照常按真实时间触发）。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(sent, greaterThan(baseline));
    handle.dispose();
  });
}
