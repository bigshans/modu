import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('设置页支持搜索设置，并能跳到对应设置/子页', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();

    // 网络代理已经挪到设置主页外面
    expect(find.text('代理服务器'), findsOneWidget);

    // 搜「代理」→ 出结果 → 点击清空搜索并定位到网络代理
    await tester.enterText(
      find.byKey(const ValueKey('settings-search-field')),
      '代理',
    );
    await tester.pumpAndSettle();
    expect(find.text('网络代理'), findsOneWidget);
    expect(find.text('网络'), findsOneWidget);
    await tester.tap(find.text('网络代理'));
    await tester.pumpAndSettle();
    expect(find.text('代理服务器'), findsOneWidget);

    // 搜子页设置「自动翻译」→ 点击进入翻译与 AI 子页
    await tester.enterText(
      find.byKey(const ValueKey('settings-search-field')),
      '自动翻译',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动翻译').last);
    await tester.pumpAndSettle();
    expect(find.text('翻译与 AI'), findsOneWidget);
    expect(find.text('默认显示双语'), findsOneWidget);

    // 返回后清空搜索，再确认订阅与网络子页里没有代理
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-search-clear')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('订阅与网络'));
    await tester.pumpAndSettle();
    expect(find.text('代理服务器'), findsNothing);
    expect(find.text('RSSHub'), findsOneWidget);
  });

  testWidgets('设置搜索无结果时给出空状态', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('settings-search-field')),
      'zzzz',
    );
    await tester.pumpAndSettle();
    expect(find.text('没有找到相关设置'), findsOneWidget);
  });
}
