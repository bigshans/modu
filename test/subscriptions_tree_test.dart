import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:modu/ui/subscriptions_page.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// 订阅管理页：文件树（文件夹可折叠，子项缩进）
Widget _foruiApp() => FTheme(
  data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
  child: MaterialApp(
    localizationsDelegates: [
      ...GlobalMaterialLocalizations.delegates,
      FLocalizations.delegate,
    ],
    supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
    home: const SubscriptionsPage(),
  ),
);

void main() {
  void addFeed(Db db, String url, String title, String? folder, {int unread = 0}) {
    final id = db.addFeed(url: url, title: title, folder: folder);
    if (unread > 0) {
      db.insertArticles(id, [
        for (var i = 0; i < unread; i++)
          ParsedItem(guid: '$url-$i', title: 't$i', summaryHtml: '<p>x</p>'),
      ], now: () => DateTime.now().millisecondsSinceEpoch);
    }
  }

  Future<Db> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite.sqlite3.openInMemory());
    addFeed(db, 'https://sspai.com/feed', '少数派', '科技', unread: 2);
    addFeed(db, 'https://blog.rust-lang.org/feed.xml', 'Rust Blog', '科技', unread: 1);
    addFeed(db, 'https://hnrss.org/frontpage', 'Hacker News', '资讯');
    addFeed(db, 'https://example.com/feed', '未分类的源', null);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: _foruiApp(),
    ));
    await tester.pumpAndSettle();
    return db;
  }

  testWidgets('文件夹是一级节点，订阅缩在它下面', (tester) async {
    final db = await pumpPage(tester);

    // 文件夹名 + 数量
    expect(find.text('科技'), findsOneWidget);
    expect(find.text('2 个'), findsOneWidget);
    expect(find.text('资讯'), findsOneWidget);
    expect(find.text('未分类'), findsOneWidget);

    // 子项默认展开
    expect(find.text('少数派'), findsOneWidget);
    expect(find.text('Rust Blog'), findsOneWidget);
    expect(find.text('Hacker News'), findsOneWidget);
    expect(find.text('未分类的源'), findsOneWidget);

    // 文件夹扇出：科技下两个订阅都缩进在同一块里（缩进通过边距实现，这里验证折叠行为）
    await tester.tap(find.text('科技'));
    await tester.pumpAndSettle();
    expect(find.text('少数派'), findsNothing);
    expect(find.text('Rust Blog'), findsNothing);
    // 别的文件夹不受影响
    expect(find.text('Hacker News'), findsOneWidget);

    await tester.tap(find.text('科技'));
    await tester.pumpAndSettle();
    expect(find.text('少数派'), findsOneWidget);
    db.close();
  });

  testWidgets('文件夹菜单能新增订阅，默认分类到该文件夹', (tester) async {
    await pumpPage(tester);

    final folderRow = find.ancestor(of: find.text('科技'), matching: find.byType(Row)).first;
    await tester.tap(
      find.descendant(of: folderRow, matching: find.byIcon(Icons.more_horiz_rounded)),
    );
    await tester.pumpAndSettle();

    expect(find.text('添加订阅'), findsOneWidget);
    await tester.tap(find.text('添加订阅'));
    await tester.pumpAndSettle();

    expect(find.text('添加订阅'), findsWidgets, reason: '弹窗标题');
    final chip = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '科技'));
    expect(chip.selected, isTrue, reason: '新订阅默认归到右键的那个文件夹');
  });

  testWidgets('文件夹菜单里有整组操作', (tester) async {
    final db = await pumpPage(tester);

    // 找到「科技」那一行里的更多按钮（订阅行也有同样的图标，别拿错）
    final folderRow = find.ancestor(of: find.text('科技'), matching: find.byType(Row)).first;
    await tester.tap(
      find.descendant(of: folderRow, matching: find.byIcon(Icons.more_horiz_rounded)),
    );
    await tester.pumpAndSettle();

    expect(find.text('全部标为已读'), findsOneWidget);
    expect(find.text('重命名文件夹'), findsOneWidget);
    expect(find.text('删除文件夹（订阅回到未分类）'), findsOneWidget);

    await tester.tap(find.text('全部标为已读'));
    await tester.pumpAndSettle();

    final tech = db.feeds().where((f) => f.folder == '科技');
    expect(tech.every((f) => f.unread == 0), isTrue);
    db.close();
  });

  test('按文件夹整组标已读只影响那一组', () {
    final db = Db.forTesting(sqlite.sqlite3.openInMemory());
    addFeed(db, 'https://a.com/feed', 'A', '科技', unread: 2);
    addFeed(db, 'https://b.com/feed', 'B', null, unread: 1);

    db.markAllRead(folder: '科技');
    final feeds = {for (final f in db.feeds()) f.title: f.unread};
    expect(feeds['A'], 0);
    expect(feeds['B'], 1);
    db.close();
  });

  testWidgets('空文件夹也显示，页底能新建文件夹', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite.sqlite3.openInMemory());
    addFeed(db, 'https://sspai.com/feed', '少数派', '科技');
    // 在侧栏建好的空文件夹，订阅管理页里也得看得见
    db.createFolder('空壳');

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: _foruiApp(),
    ));
    await tester.pumpAndSettle();

    expect(find.text('空壳'), findsOneWidget);
    expect(find.text('空文件夹'), findsOneWidget);

    await tester.tap(find.text('新建文件夹'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '读书');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(find.text('读书'), findsOneWidget);
    expect(db.folderNames(), contains('读书'));
    db.close();
  });

  testWidgets('订阅管理页也能拖动文件夹调整顺序', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final db = await pumpPage(tester);
    expect(db.folderNames(), ['科技', '资讯']);

    final target = tester.getRect(find.text('科技'));
    final gesture = await tester.startGesture(tester.getCenter(find.text('资讯')));
    await tester.pump(const Duration(milliseconds: 60));
    await gesture.moveTo(Offset(target.center.dx, target.top + 4));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(db.folderNames(), ['资讯', '科技']);
    expect(
      tester.getTopLeft(find.text('资讯')).dy,
      lessThan(tester.getTopLeft(find.text('科技')).dy),
    );
    db.close();
  });

  testWidgets('手机上「全部更新」只留图标，不占标题位置', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite.sqlite3.openInMemory());
    addFeed(db, 'https://sspai.com/feed', '少数派', '科技');

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: _foruiApp(),
    ));
    await tester.pumpAndSettle();

    expect(find.text('全部更新'), findsNothing);
    expect(find.byTooltip('全部更新'), findsOneWidget);
    // 标题整行留给「订阅管理 · N 个」
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.sync_rounded)),
      findsOneWidget,
    );
    db.close();
  });
}
