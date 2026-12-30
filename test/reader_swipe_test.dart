import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_view.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Db db;
  late int id;
  late int prev;
  late int next;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(feedId, [
      ParsedItem(
        guid: 'g',
        title: 'English Article Title',
        url: 'https://x.com/a',
        contentHtml: '<p>${'Full article body paragraph text here. ' * 20}</p>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    id = db.articles().first.id;
    prev = 0;
    next = 0;
  });

  tearDown(() => db.close());

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: ReaderView(
            articleId: id,
            markReadOnOpen: false,
            onPrevious: () => prev++,
            onNext: () => next++,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  /// 从阅读区中心划一段，[steps] 控制中途停顿，用来模拟"快划/慢拖"
  Future<void> swipe(WidgetTester tester, Offset total, {int steps = 1, int ms = 30}) async {
    final start = tester.getCenter(find.byType(ReaderView));
    final g = await tester.startGesture(start);
    final step = Offset(total.dx / steps, total.dy / steps);
    for (var i = 0; i < steps; i++) {
      await tester.pump(Duration(milliseconds: ms));
      await g.moveBy(step);
    }
    await g.up();
    await tester.pumpAndSettle();
  }

  testWidgets('左划下一篇、右划上一篇', (tester) async {
    await pump(tester);

    await swipe(tester, const Offset(-320, 0));
    expect(next, 1, reason: '往左划是下一篇');
    expect(prev, 0);

    await swipe(tester, const Offset(320, 0));
    expect(prev, 1, reason: '往右划是上一篇');
  });

  testWidgets('灵敏度：短距离快划也算', (tester) async {
    await pump(tester);

    await swipe(tester, const Offset(-50, 4));
    expect(next, 1, reason: '50px 的快速横划应该算');

    await swipe(tester, const Offset(0, -140));
    expect(next, 1, reason: '竖向滚动不该翻页');
    expect(prev, 0);
  });

  testWidgets('灵敏度：手指回摆也还能翻（按最大位移判定）', (tester) async {
    await pump(tester);

    final start = tester.getCenter(find.byType(ReaderView));
    final g = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 30));
    await g.moveBy(const Offset(-120, 0));
    await tester.pump(const Duration(milliseconds: 30));
    await g.moveBy(const Offset(90, 0)); // 回摆到只偏 30px
    await tester.pump(const Duration(milliseconds: 30));
    await g.up();
    await tester.pumpAndSettle();

    expect(next, 1);
  });

  testWidgets('拖动时页面跟手横移，没到阈值松手弹回', (tester) async {
    await pump(tester);
    final start = tester.getCenter(find.byType(ReaderView));
    final g = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 30));
    await g.moveBy(const Offset(-24, 0));
    await tester.pump();

    double swipeDx() => tester
        .widget<Transform>(find.byKey(const ValueKey('reader-swipe-layer')))
        .transform
        .getTranslation()
        .x;
    expect(swipeDx(), lessThan(-5), reason: '横向拖动时页面应跟手左移');

    await g.up();
    await tester.pumpAndSettle();
    expect(next, 0, reason: '24px 没到翻页阈值，不应该切文章');
    expect(swipeDx().abs(), lessThan(1), reason: '松手后应弹回原位');
  });

  testWidgets('灵敏度：慢慢拖不算（多半是在选字）', (tester) async {
    await pump(tester);

    // 判断"拖了多久"用的是真实时钟，所以这里必须真的等
    final start = tester.getCenter(find.byType(ReaderView));
    await tester.runAsync(() async {
      final g = await tester.startGesture(start);
      for (var i = 0; i < 15; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await g.moveBy(const Offset(-5, 0));
      }
      await g.up();
    });
    await tester.pumpAndSettle();
    expect(next, 0, reason: '拖了 1.5 秒的慢速横移不算翻页');
  });
}
