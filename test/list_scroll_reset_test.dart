import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/article_list.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('切换订阅 / 筛选后列表回到顶部', (tester) async {
    tester.view.physicalSize = const Size(800, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoReadOnView', '0');
    final feedA = db.addFeed(url: 'https://a.com/f', title: 'A 源');
    final feedB = db.addFeed(url: 'https://b.com/f', title: 'B 源');
    final now = DateTime.now().millisecondsSinceEpoch;
    // 两个源各 80 篇，保证列表够长、滚得动
    for (final pair in [(feedA, 'A'), (feedB, 'B')]) {
      db.insertArticles(
        pair.$1,
        List.generate(
          80,
          (i) => ParsedItem(
            guid: '${pair.$2}$i',
            title: '${pair.$2} 文章 $i',
            url: 'https://x.com/${pair.$2}$i',
            publishedAt: DateTime.fromMillisecondsSinceEpoch(now - i * 60000),
            summaryHtml: '<p>摘要 $i</p>',
          ),
        ),
        now: () => now,
      );
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: FTheme(
          data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
          child: MaterialApp(
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              FLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            home: Scaffold(body: ArticleList(selectedId: null, onOpen: (_) {})),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = find.byType(Scrollable).first;

    // 滚到下面
    await tester.drag(find.byType(ListView), const Offset(0, -1200));
    await tester.pumpAndSettle();
    final pos = tester.state<ScrollableState>(scrollable).position;
    expect(pos.pixels, greaterThan(300), reason: '先确认真的滚下去了');

    // 切到另一个源：应当回到顶部
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ArticleList)),
    );
    container.read(selectionProvider.notifier).selectFeed(feedB);
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      0,
      reason: '换订阅后新列表应从头开始看',
    );

    // 再滚下去，然后切筛选（未读）也要回顶
    await tester.drag(find.byType(ListView), const Offset(0, -1200));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      greaterThan(300),
    );
    container.read(selectionProvider.notifier).setFilter(FeedFilter.unread);
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      0,
      reason: '换筛选条件后也应回到顶部',
    );

    db.close();
  });

  testWidgets('收藏星标紧贴时间，中间不空一截', (tester) async {
    tester.view.physicalSize = const Size(800, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoReadOnView', '0');
    final feedId = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(feedId, [
      ParsedItem(
        guid: 'g',
        title: '一篇文章',
        url: 'https://x.com/a',
        publishedAt: DateTime.now(),
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;
    db.setStarred(id, true);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: FTheme(
          data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
          child: MaterialApp(
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              FLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            home: Scaffold(body: ArticleList(selectedId: null, onOpen: (_) {})),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final star = find.byIcon(Icons.star_rounded);
    expect(star, findsOneWidget);

    // 找到同一行里的时间文字（右侧那个相对时间）
    final timeText = find.text('刚刚');
    expect(timeText, findsOneWidget);

    final starRect = tester.getRect(star);
    final timeRect = tester.getRect(timeText);
    // 星标在时间左边，且间距很小（星星宽度 12 + 4 间隙 = 16 左右）
    final gap = timeRect.left - starRect.right;
    expect(gap, greaterThanOrEqualTo(0));
    expect(gap, lessThanOrEqualTo(6), reason: '星标和时间之间不该空出一大截');

    db.close();
  });
}
