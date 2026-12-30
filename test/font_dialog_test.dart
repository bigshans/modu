import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/system_fonts.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:sqlite3/sqlite3.dart';

class _FakeFonts {
  static Future<List<String>> many() async =>
      [for (var i = 0; i < 500; i++) 'Font Family $i'];
}

void main() {
  testWidgets('系统字体上千个也靠虚拟滚动：只构建可见项，可搜索', (tester) async {
    // 用一份大列表替换真实系统字体
    SystemFonts.debugOverride = _FakeFonts.many;

    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('readerFont', ReaderFont.system.name);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: MaterialApp(
        theme: buildTheme(AppPalette.light),
        home: const SettingsPage(),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('选择字体'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择字体'));
    await tester.pumpAndSettle();

    // 虚拟滚动：列表项只在可见时才构建
    expect(find.text('Font Family 0'), findsOneWidget);
    expect(find.text('Font Family 200'), findsNothing, reason: '屏幕外的不会被构建');

    // 搜索能筛出来
    // 行里永远用默认字体（换字体要加载字体文件，拖动滚动条会批量加载）
    final row = tester.widget<Text>(
      find.descendant(of: find.byType(ListView), matching: find.text('Font Family 0')),
    );
    expect(row.style?.fontFamily, isNull);

    // 顶部有独立的预览区（同一个字体给中文/英文/数字几种样例），高度固定
    expect(find.text('墨读RSS · 二〇二六'), findsOneWidget);
    expect(find.textContaining('quick brown fox'), findsOneWidget);
    final previewBox = tester.getSize(find.byType(AlertDialog));
    expect(previewBox.height, greaterThan(0));

    // 弹窗里不该再有开关
    expect(
      find.descendant(of: find.byType(AlertDialog), matching: find.byType(Switch)),
      findsNothing,
    );

    await tester.enterText(find.byType(TextField).last, 'Font Family 200');
    await tester.pumpAndSettle();
    // 输入框本身也算一个同名 widget，这里只看列表项
    final item = find.descendant(
      of: find.byType(ListView),
      matching: find.text('Font Family 200'),
    );
    expect(item, findsOneWidget);

    // 点一下只是选中，不会立刻应用；点「应用」才生效
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget, reason: '点击不该关掉弹窗');
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Font Family 200'), findsOneWidget, reason: '设置页显示选中的字体');

    SystemFonts.debugOverride = null;
    db.close();
  });
}
