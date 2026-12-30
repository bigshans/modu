import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
testWidgets('设置页把规则地址亮出来，方便手动下载/粘贴', (tester) async {
    // 一屏放得下整个设置页，否则靠后的行根本不会被建出来
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('rsshubInstances', 'https://mine.example');
    await tester.pumpWidget(ProviderScope(
      overrides: [
        dbProvider.overrideWithValue(db),
        // 别让单测去联网
        rssHubAutoRefreshProvider.overrideWithValue(false),
      ],
      child: const MaterialApp(home: SettingsPage()),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('订阅与网络'));
    await tester.pumpAndSettle();
    expect(
      find.text('https://mine.example/api/radar/rules'),
      findsOneWidget,
    );
    db.close();
  });

  testWidgets('实例是单选：弹窗里点另一行就切过去', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('rsshubInstances', 'https://a.example\nhttps://b.example');
    db.setSetting('rsshubInstance', 'https://a.example');

    await tester.pumpWidget(ProviderScope(
      overrides: [
        dbProvider.overrideWithValue(db),
        rssHubAutoRefreshProvider.overrideWithValue(false),
      ],
      child: const MaterialApp(home: SettingsPage()),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('订阅与网络'));
    await tester.pumpAndSettle();

    // 设置页只露当前在用的那一条
    expect(find.text('a.example（共 2 个）'), findsOneWidget);
    expect(find.text('b.example'), findsNothing);

    // 管理和切换都在弹窗里
    await tester.tap(find.text('管理实例'));
    await tester.pumpAndSettle();
    expect(find.text('b.example'), findsOneWidget);

    await tester.tap(find.text('b.example'));
    await tester.pumpAndSettle();
    expect(db.setting('rsshubInstance'), 'https://b.example');

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('b.example（共 2 个）'), findsOneWidget);
    db.close();
  });

  testWidgets('取消会把实例配置退回去', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('rsshubInstances', 'https://a.example\nhttps://b.example');
    db.setSetting('rsshubInstance', 'https://a.example');
    final feedId = db.addFeed(
      url: 'https://a.example/twitter/user/xxx',
      title: '推特',
      rsshubBase: 'https://a.example',
    );

    await tester.pumpWidget(ProviderScope(
      overrides: [
        dbProvider.overrideWithValue(db),
        rssHubAutoRefreshProvider.overrideWithValue(false),
      ],
      child: const MaterialApp(home: SettingsPage()),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('订阅与网络'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('管理实例'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('b.example'));
    await tester.pumpAndSettle();
    // 先确实切过去了
    expect(db.feed(feedId)!.url, 'https://b.example/twitter/user/xxx');

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(db.setting('rsshubInstance'), 'https://a.example');
    expect(db.feed(feedId)!.url, 'https://a.example/twitter/user/xxx');
    expect(find.text('a.example（共 2 个）'), findsOneWidget);
    db.close();
  });
}
