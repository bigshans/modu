import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modu/app.dart';

/// 模拟 app.dart 的界面缩放包装：MaterialApp.builder 里按 uiScale 放大逻辑尺寸，
/// 再用 FittedBox 缩回窗口大小。
Widget _app(double scale) => MaterialApp(
  builder: (context, child) {
    final mq = MediaQuery.of(context);
    final scaled = scaleMediaQueryForUiScale(mq, scale);
    if (scale == 1.0) return child!;
    return MediaQuery(
      data: scaled,
      child: FittedBox(
        fit: BoxFit.contain,
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: scaled.size.width,
          height: scaled.size.height,
          child: child,
        ),
      ),
    );
  },
  home: Scaffold(
    body: Column(
      children: [
        const Expanded(child: SizedBox()),
        Container(key: const Key('composer'), height: 60, color: Colors.red),
      ],
    ),
  ),
);

void main() {
  test('scaleMediaQueryForUiScale 按同一比例放大尺寸、系统栏与输入法高度', () {
    const mq = MediaQueryData(
      size: Size(400, 800),
      padding: EdgeInsets.only(top: 24, bottom: 16),
      viewPadding: EdgeInsets.only(top: 24, bottom: 16),
      viewInsets: EdgeInsets.only(bottom: 300),
    );
    final scaled = scaleMediaQueryForUiScale(mq, 0.9);
    expect(scaled.size.width, closeTo(400 / 0.9, 1e-6));
    expect(scaled.size.height, closeTo(800 / 0.9, 1e-6));
    expect(scaled.padding.top, closeTo(24 / 0.9, 1e-6));
    expect(scaled.padding.bottom, closeTo(16 / 0.9, 1e-6));
    expect(scaled.viewPadding.bottom, closeTo(16 / 0.9, 1e-6));
    expect(scaled.viewInsets.bottom, closeTo(300 / 0.9, 1e-6));
    expect(identical(scaleMediaQueryForUiScale(mq, 1.0), mq), isTrue);
  });

  testWidgets('界面缩放 0.9 且键盘弹起时，底部输入框正好贴在键盘上方', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);

    // 键盘高 300，输入框底部应该在 y = 500，而不是缩放过之后还往下多出 30px
    await tester.pumpWidget(_app(0.9));
    await tester.pumpAndSettle();
    final scaledRect = tester.getRect(find.byKey(const Key('composer')));
    expect(scaledRect.bottom, closeTo(800 - 300, 0.5));

    // 不缩放时行为不变
    await tester.pumpWidget(_app(1.0));
    await tester.pumpAndSettle();
    final normalRect = tester.getRect(find.byKey(const Key('composer')));
    expect(normalRect.bottom, closeTo(800 - 300, 0.5));
  });
}
