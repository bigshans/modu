import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:modu/data/db.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:modu/ui/sidebar.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('文件夹实体', () {
    test('空文件夹也能建、能查到、能删', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      db.createFolder('空文件夹');
      expect(db.folderNames(), contains('空文件夹'));

      db.deleteFolder('空文件夹');
      expect(db.folderNames(), isNot(contains('空文件夹')));
      db.close();
    });

    test('重命名空文件夹', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      db.createFolder('旧名字');
      db.renameFolder('旧名字', '新名字');
      expect(db.folderNames(), contains('新名字'));
      expect(db.folderNames(), isNot(contains('旧名字')));
      db.close();
    });

    test('把订阅移进不存在的文件夹会自动建', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      final id = db.addFeed(url: 'https://x.com/f', title: 'X');
      db.setFeedFolder(id, '科技');
      expect(db.folderNames(), contains('科技'));
      expect(db.feeds().first.folder, '科技');
      db.close();
    });

    test('重启后空文件夹还在（落库，不是内存态）', () {
      final raw = sqlite3.openInMemory();
      final db = Db.forTesting(raw);
      db.createFolder('重要');
      final db2 = Db.forTesting(raw); // 模拟重启
      expect(db2.folderNames(), contains('重要'));
      db2.close();
    });

    test('文件夹顺序能调整并持久化，重命名保留位置', () {
      final raw = sqlite3.openInMemory();
      final db = Db.forTesting(raw);
      db.createFolder('科技');
      db.createFolder('设计');
      db.createFolder('读书');
      expect(db.folderNames(), ['科技', '设计', '读书']);

      db.reorderFolders(['读书', '科技', '设计']);
      expect(db.folderNames(), ['读书', '科技', '设计']);

      db.renameFolder('科技', '编程');
      expect(db.folderNames(), ['读书', '编程', '设计']);

      final db2 = Db.forTesting(raw); // 模拟重启
      expect(db2.folderNames(), ['读书', '编程', '设计']);
      db2.close();
    });
  });

  testWidgets('侧栏能看到空文件夹', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.createFolder('空文件夹');
    db.addFeed(url: 'https://x.com/f', title: '有订阅的源');

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: FTheme(
        data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
        child: MaterialApp(
          localizationsDelegates: [
            ...GlobalMaterialLocalizations.delegates,
            FLocalizations.delegate,
          ],
          supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
          home: const Scaffold(body: SizedBox(width: 260, child: Sidebar())),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('空文件夹'), findsOneWidget);
    expect(find.text('未分类'), findsOneWidget, reason: '有文件夹时会显示未分类分组');
    db.close();
  });
}
