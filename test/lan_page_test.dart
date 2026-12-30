import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/lan_sync_page.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('进入页面就启动同步服务，可以手动停止', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.addFeed(url: 'https://a.com/feed', title: 'A', folder: '科技');

    await tester.runAsync(() async {
      await tester.pumpWidget(ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: const MaterialApp(home: LanSyncPage()),
      ));
      // 起服务是真实 I/O，等它一下
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();

    expect(find.text('局域网同步'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget, reason: '不用点按钮，二维码直接出来');
    expect(find.textContaining('http://'), findsWidgets);
    expect(find.text('停止'), findsOneWidget);
    expect(find.text('重新开启同步服务'), findsNothing);

    // 手动停止
    await tester.runAsync(() async {
      await tester.tap(find.text('停止'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    expect(find.byType(QrImageView), findsNothing);
    expect(find.text('重新开启同步服务'), findsOneWidget);
    db.close();
  });

  testWidgets('没有订阅也能起服务，不会报错', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    await tester.runAsync(() async {
      await tester.pumpWidget(ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: const MaterialApp(home: LanSyncPage()),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();

    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.textContaining('还没有订阅'), findsNothing);
    db.close();
  });
}
