import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/article_list.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:modu/ui/home_page.dart';
import 'package:modu/ui/reader_view.dart';
import 'package:sqlite3/sqlite3.dart';

Widget _foruiApp(Widget home) => FTheme(
  data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
  child: MaterialApp(
    localizationsDelegates: [
      ...GlobalMaterialLocalizations.delegates,
      FLocalizations.delegate,
    ],
    supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
    home: home,
  ),
);

void main() {
  testWidgets('手机上点开未读文章：写库、变灰、计数减一、行还在', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    // 这条测的是「点开才标已读」，先把浏览自动已读关掉
    db.setSetting('autoReadOnView', '0');
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(guid: 'a', title: 'Article One', summaryHtml: '<p>body one here.</p>'),
      ParsedItem(guid: 'b', title: 'Article Two', summaryHtml: '<p>body two here.</p>'),
    ], now: () => DateTime.now().millisecondsSinceEpoch);

    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: _foruiApp(const HomePage()),
    ));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(tester.element(find.byType(HomePage)));
    container.read(selectionProvider.notifier).setFilter(FeedFilter.unread);
    await tester.pumpAndSettle();

    expect(container.read(articlesProvider).value!.total, 2);
    expect(container.read(feedsProvider).fold<int>(0, (n, f) => n + f.unread), 2);

    await tester.tap(find.text('Article One'));
    await tester.pumpAndSettle();

    // 阅读页开了，文章在库里标成已读
    expect(find.byType(ReaderView), findsOneWidget);
    expect(db.articles().firstWhere((a) => a.title == 'Article One').read, isTrue);

    // 未读数：顶部 + 侧栏都减一
    final page = container.read(articlesProvider).value!;
    expect(page.total, 1, reason: '顶部未读数要立刻减一');
    expect(container.read(feedsProvider).fold<int>(0, (n, f) => n + f.unread), 1,
        reason: '侧栏未读徽章也要跟着减');

    // 行还在，只是变成已读
    final row = page.items.firstWhere((a) => a.title == 'Article One');
    expect(row.read, isTrue);
    expect(page.items.length, 2, reason: '未读视图里刚读过的行不该立刻消失');

    // 返回后依然如此
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderView), findsNothing);
    final back = container.read(articlesProvider).value!;
    expect(back.items.length, 2);
    expect(back.total, 1);

    // 刷新一次才真正移出未读列表
    await container.read(articlesProvider.notifier).reload();
    await tester.pumpAndSettle();
    final reloaded = container.read(articlesProvider).value!;
    expect(reloaded.items.map((a) => a.title), ['Article Two']);
    expect(reloaded.total, 1);

    db.close();
  });

  testWidgets('浏览到就自动标已读（可见停留即可）', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(guid: 'a', title: 'Seen Article', summaryHtml: '<p>body here.</p>'),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: _foruiApp(
        Scaffold(body: ArticleList(selectedId: null, onOpen: (_) {})),
      ),
    ));
    await tester.pump();
    expect(db.article(id)!.read, isFalse);

    // 停留超过 900ms + 300ms 批量写库
    await tester.pump(const Duration(milliseconds: 1500));

    expect(db.article(id)!.read, isTrue, reason: '在视野里停留够久就算读过');
    db.close();
  });

  testWidgets('自动已读按从上到下逐条推进', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(
        guid: 'new',
        title: 'Newer On Top',
        summaryHtml: '<p>newer body.</p>',
        publishedAt: DateTime(2024, 5, 2),
      ),
      ParsedItem(
        guid: 'old',
        title: 'Older Below',
        summaryHtml: '<p>older body.</p>',
        publishedAt: DateTime(2024, 5, 1),
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final rows = db.articles();
    final newId = rows.firstWhere((a) => a.title == 'Newer On Top').id;
    final oldId = rows.firstWhere((a) => a.title == 'Older Below').id;

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: _foruiApp(
        Scaffold(body: ArticleList(selectedId: null, onOpen: (_) {})),
      ),
    ));
    await tester.pump(); // 首帧 + 可见性上报

    // 第一拍：只标最上面那条
    await tester.pump(const Duration(milliseconds: 200));
    expect(db.article(newId)!.read, isTrue, reason: '先标最上面的（较新的那条）');
    expect(db.article(oldId)!.read, isFalse, reason: '下面的还没轮到');

    // 第二拍：轮到下面那条
    await tester.pump(const Duration(milliseconds: 200));
    expect(db.article(oldId)!.read, isTrue);

    // 收尾：拆掉列表，把计数的定时器跑完
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 400));
    db.close();
  });

  testWidgets('关掉「浏览过就算已读」就不自动标', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoReadOnView', '0');
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(guid: 'a', title: 'Seen Article', summaryHtml: '<p>body here.</p>'),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: _foruiApp(
        Scaffold(body: ArticleList(selectedId: null, onOpen: (_) {})),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 1500));

    expect(db.article(id)!.read, isFalse);
    db.close();
  });
}
