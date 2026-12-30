import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('设置页老实说明后台更新的边界', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;

    // 把窗口拉高，一屏装下设置页，省得滚动
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: const MaterialApp(home: SettingsPage()),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('订阅与网络'));
    await tester.pumpAndSettle();

    expect(find.textContaining('交给系统调度'), findsOneWidget);
    expect(find.textContaining('划掉之后不会再自动更新'), findsOneWidget);
    db.close();
    debugDefaultTargetPlatformOverride = null;
  });
}
