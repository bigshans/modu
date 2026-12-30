import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/article_image.dart';

void main() {
  testWidgets('加载失败的图片露出地址，可以复制', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(AppPalette.light),
      home: const AppColors(
        palette: AppPalette.light,
        child: Scaffold(
          body: ArticleImage(url: 'https://cdn.example.com/broken.png'),
        ),
      ),
    ));
    // 测试环境里网络图片必然失败：等自动重试走完（900ms 后重试一次）
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 1));
    }

    // 失败态显示地址和「复制地址」按钮
    expect(find.text('https://cdn.example.com/broken.png'), findsOneWidget);
    expect(find.text('复制地址'), findsOneWidget);

    // 点复制：地址写进剪贴板并给提示
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.tap(find.text('复制地址'));
    await tester.pump();
    expect(copied, 'https://cdn.example.com/broken.png');
    expect(find.text('图片地址已复制'), findsOneWidget);
  });
}
