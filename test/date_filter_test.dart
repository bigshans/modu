import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/article_list.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/date_filter_dialog.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:sqlite3/sqlite3.dart';

/// 某天 00:00 的本地时间毫秒数（和 DateFilter 的换算口径一致）
int dayStart(int y, int m, int d) => DateTime(y, m, d).millisecondsSinceEpoch;

void main() {
  group('Db 按日期筛选', () {
    late Db db;
    late int feed;

    setUp(() {
      db = Db.forTesting(sqlite3.openInMemory());
      feed = db.addFeed(url: 'https://x.com/f', title: 'X');
      db.insertArticles(
        feed,
        [
          // 19 日 23:59:59 和 20 日 00:00 刚好卡在边界两侧
          ParsedItem(
            guid: 'a19',
            title: '19 日文章',
            publishedAt: DateTime(2026, 12, 19, 23, 59, 59),
          ),
          ParsedItem(
            guid: 'a20',
            title: '20 日凌晨',
            publishedAt: DateTime(2026, 12, 20, 0, 0),
          ),
          ParsedItem(
            guid: 'a20b',
            title: '20 日中午',
            publishedAt: DateTime(2026, 12, 20, 12, 30),
          ),
          // 没有发布时间：按入库时间（created_at）算
          ParsedItem(guid: 'no-pub', title: '20 日入库无发布时间'),
          ParsedItem(
            guid: 'a21',
            title: '21 日凌晨',
            publishedAt: DateTime(2026, 12, 21, 0, 0),
          ),
        ],
        now: () => DateTime(2026, 12, 20, 8, 0).millisecondsSinceEpoch,
      );
    });

    tearDown(() => db.close());

    test('精确查某一天：左闭右开，包含没有发布时间按入库时间算的文章', () {
      final titles = db
          .articles(
            dateFrom: dayStart(2026, 12, 20),
            dateTo: dayStart(2026, 12, 21),
          )
          .map((a) => a.title)
          .toList();
      expect(titles, ['20 日中午', '20 日入库无发布时间', '20 日凌晨']);
    });

    test('日期区间与 count、articlesPage 口径一致', () {
      final from = dayStart(2026, 12, 20);
      final to = dayStart(2026, 12, 22);
      final page = db.articlesPage(dateFrom: from, dateTo: to);
      expect(page.total, 4);
      expect(page.items.map((a) => a.title), [
        '21 日凌晨',
        '20 日中午',
        '20 日入库无发布时间',
        '20 日凌晨',
      ]);
      expect(
        db.countArticles(dateFrom: from, dateTo: to),
        page.items.length,
      );
      expect(db.articles(dateFrom: from, dateTo: to), hasLength(4));
    });

    test('只选开始日期 / 只选结束日期都生效', () {
      expect(
        db
            .articles(dateFrom: dayStart(2026, 12, 21))
            .map((a) => a.title)
            .toList(),
        ['21 日凌晨'],
      );
      expect(
        db
            .articles(dateTo: dayStart(2026, 12, 20))
            .map((a) => a.title)
            .toList(),
        ['19 日文章'],
      );
    });

    test('日期筛选可以和搜索、未读筛选叠加', () {
      db.insertArticles(
        feed,
        [
          ParsedItem(
            guid: 'search-hit',
            title: '特别关键词',
            publishedAt: DateTime(2026, 12, 20, 9, 0),
          ),
        ],
        now: () => DateTime(2026, 12, 20, 8, 0).millisecondsSinceEpoch,
      );
      final titles = db
          .articles(
            query: '特别关键词',
            dateFrom: dayStart(2026, 12, 20),
            dateTo: dayStart(2026, 12, 21),
          )
          .map((a) => a.title)
          .toList();
      expect(titles, ['特别关键词']);
      expect(
        db.countArticles(
          query: '特别关键词',
          unreadOnly: true,
          dateFrom: dayStart(2026, 12, 19),
          dateTo: dayStart(2026, 12, 20),
        ),
        0,
        reason: '19 日只有别的文章，条件叠加后应为空',
      );
    });
  });

  group('DateFilter 状态', () {
    test('按本地日期换算成半开区间的毫秒时间戳', () {
      final f = DateFilter(
        from: DateTime(2026, 12, 20, 15, 30),
        to: DateTime(2026, 12, 20, 23, 59),
      );
      // 只取到天
      expect(f.from, DateTime(2026, 12, 20));
      expect(f.to, DateTime(2026, 12, 20));
      expect(f.isActive, isTrue);
      expect(f.label, '2026-12-20');
      expect(f.fromMillis, dayStart(2026, 12, 20));
      expect(f.toMillis, dayStart(2026, 12, 21));
    });

    test('区间 / 单边 / 空 的标签', () {
      expect(
        DateFilter(
          from: DateTime(2026, 12, 1),
          to: DateTime(2026, 12, 3),
        ).label,
        '2026-12-01 ~ 2026-12-03',
      );
      expect(DateFilter(from: DateTime(2026, 12, 1)).label, '2026-12-01 起');
      expect(DateFilter(to: DateTime(2026, 12, 1)).label, '至 2026-12-01');
      expect(DateFilter().isActive, isFalse);
      expect(DateFilter().label, '');
    });

    test('开始晚于结束自动对调；setDay / clear 正常', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(dateFilterProvider.notifier);

      notifier.setRange(
        from: DateTime(2026, 12, 10, 8),
        to: DateTime(2026, 12, 5, 20),
      );
      expect(container.read(dateFilterProvider).from, DateTime(2026, 12, 5));
      expect(container.read(dateFilterProvider).to, DateTime(2026, 12, 10));

      notifier.setFrom(DateTime(2026, 12, 20));
      expect(container.read(dateFilterProvider).from, DateTime(2026, 12, 10));
      expect(container.read(dateFilterProvider).to, DateTime(2026, 12, 20));

      notifier.setDay(DateTime(2026, 12, 28, 9, 15));
      var f = container.read(dateFilterProvider);
      expect(f.from, DateTime(2026, 12, 28));
      expect(f.to, DateTime(2026, 12, 28));
      expect(f.fromMillis, dayStart(2026, 12, 28));
      expect(f.toMillis, dayStart(2026, 12, 29));

      notifier.clear();
      f = container.read(dateFilterProvider);
      expect(f.isActive, isFalse);
    });
  });

  group('列表页日期筛选 UI', () {
    Db makeDb() {
      final db = Db.forTesting(sqlite3.openInMemory());
      db.setSetting('autoReadOnView', '0');
      final feed = db.addFeed(url: 'https://x.com/f', title: 'X');
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      db.insertArticles(
        feed,
        [
          ParsedItem(
            guid: 'today',
            title: '今天的文章',
            publishedAt: DateTime(today.year, today.month, today.day, 9),
          ),
          ParsedItem(
            guid: 'yesterday',
            title: '昨天的文章',
            publishedAt: DateTime(today.year, today.month, today.day - 1, 9),
          ),
          ParsedItem(
            guid: 'old',
            title: '很久以前',
            publishedAt: DateTime(today.year, today.month, today.day - 30, 9),
          ),
        ],
        now: () => today.millisecondsSinceEpoch,
      );
      return db;
    }

    Future<void> pumpList(WidgetTester tester, Db db) async {
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [dbProvider.overrideWithValue(db)],
          child: FTheme(
            // 测试环境用 Ahem 字体（等宽方块），Forui 日历头部在中文字号下会溢出，
            // 缩到 0.75 倍模拟真实字体的宽度，仅影响测试渲染。
            data: () {
              final base = buildForuiTheme(
                paletteWithAccent(Brightness.light, null),
              );
              return FThemeData(
                touch: false,
                colors: base.colors,
                typography: base.typography.scale(sizeScalar: 0.65),
              );
            }(),
            child: MaterialApp(
              localizationsDelegates: [
                ...GlobalMaterialLocalizations.delegates,
                FLocalizations.delegate,
              ],
              supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
              home: Scaffold(
                body: ArticleList(selectedId: null, onOpen: (_) {}),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('顶部日历按钮打开弹窗，选「昨天」点确定后列表只剩昨天的文章，清除恢复', (
      tester,
    ) async {
      final db = makeDb();
      addTearDown(db.close);
      await pumpList(tester, db);

      expect(find.text('今天的文章'), findsOneWidget);
      expect(find.text('昨天的文章'), findsOneWidget);
      expect(find.text('很久以前'), findsOneWidget);

      // 顶部有日历按钮，点开弹窗
      await tester.tap(find.byKey(const ValueKey('date-filter-button')));
      await tester.pumpAndSettle();
      expect(find.byType(DateFilterDialog), findsOneWidget);
      expect(find.text('按日期筛选'), findsOneWidget);

      // 选「昨天」只是改草稿：弹窗没关、筛选还没生效
      await tester.tap(find.byKey(const ValueKey('date-filter-preset-yesterday')));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ArticleList)),
      );
      expect(container.read(dateFilterProvider).isActive, isFalse);

      // 点「确定」才生效并关掉弹窗
      await tester.tap(find.byKey(const ValueKey('date-filter-dialog-apply')));
      await tester.pumpAndSettle();
      expect(find.byType(DateFilterDialog), findsNothing);
      final df = container.read(dateFilterProvider);
      expect(df.isActive, isTrue);
      expect(df.from, df.to);
      expect(find.text('昨天的文章'), findsOneWidget);
      expect(find.text('今天的文章'), findsNothing);
      expect(find.text('很久以前'), findsNothing);

      // 顶部出现当前筛选条
      expect(find.byKey(const ValueKey('date-filter-bar')), findsOneWidget);
      expect(find.text(df.label), findsOneWidget);

      // 点「清除」恢复全部
      await tester.tap(find.byKey(const ValueKey('date-filter-clear')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('date-filter-bar')), findsNothing);
      expect(find.text('今天的文章'), findsOneWidget);
      expect(find.text('昨天的文章'), findsOneWidget);
      expect(find.text('很久以前'), findsOneWidget);
    });

    testWidgets('弹窗里点开始/结束日期会打开 Forui 日历，选完后确定生效', (tester) async {
      final db = makeDb();
      addTearDown(db.close);
      await pumpList(tester, db);

      await tester.tap(find.byKey(const ValueKey('date-filter-button')));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ArticleList)),
      );
      final now = DateTime.now();

      // 点开始日期 → 弹出 Forui 日历
      await tester.tap(find.byKey(const ValueKey('date-filter-from')));
      await tester.pumpAndSettle();

      // 选本月 15 号（只改草稿）
      await tester.tap(find.text('15').last);
      await tester.pumpAndSettle();
      expect(container.read(dateFilterProvider).isActive, isFalse);

      // 点结束日期 → 选本月 20 号
      await tester.tap(find.byKey(const ValueKey('date-filter-to')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('20').last);
      await tester.pumpAndSettle();
      expect(container.read(dateFilterProvider).isActive, isFalse);

      // 弹窗里的「确定」才应用到列表
      await tester.tap(find.byKey(const ValueKey('date-filter-dialog-apply')));
      await tester.pumpAndSettle();
      final df = container.read(dateFilterProvider);
      expect(df.from, DateTime(now.year, now.month, 15));
      expect(df.to, DateTime(now.year, now.month, 20));
    });

    testWidgets('弹窗里点取消不改动当前筛选', (tester) async {
      final db = makeDb();
      addTearDown(db.close);
      await pumpList(tester, db);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ArticleList)),
      );
      // 先设一个已经生效的筛选
      container
          .read(dateFilterProvider.notifier)
          .setDay(DateTime.now());
      await tester.pumpAndSettle();
      final before = container.read(dateFilterProvider);

      await tester.tap(find.byKey(const ValueKey('date-filter-button')));
      await tester.pumpAndSettle();
      // 改成「昨天」然后取消
      await tester.tap(find.byKey(const ValueKey('date-filter-preset-yesterday')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('date-filter-dialog-cancel')));
      await tester.pumpAndSettle();

      expect(container.read(dateFilterProvider), before);
    });

    testWidgets('弹窗里的「清除」清空草稿，点确定后取消筛选', (tester) async {
      final db = makeDb();
      addTearDown(db.close);
      await pumpList(tester, db);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ArticleList)),
      );
      container
          .read(dateFilterProvider.notifier)
          .setDay(DateTime.now());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('date-filter-bar')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('date-filter-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('date-filter-dialog-clear')));
      await tester.pumpAndSettle();
      // 还没确定，当前筛选保持不变
      expect(container.read(dateFilterProvider).isActive, isTrue);
      await tester.tap(find.byKey(const ValueKey('date-filter-dialog-apply')));
      await tester.pumpAndSettle();
      expect(container.read(dateFilterProvider).isActive, isFalse);
      expect(find.byKey(const ValueKey('date-filter-bar')), findsNothing);
    });

    testWidgets('日期筛选没有结果时给出对应空状态', (tester) async {
      final db = makeDb();
      addTearDown(db.close);
      await pumpList(tester, db);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ArticleList)),
      );
      // 选一个 10 年前的日子
      container
          .read(dateFilterProvider.notifier)
          .setDay(DateTime(2015, 1, 1));
      await tester.pumpAndSettle();
      expect(find.text('这段时间没有文章'), findsOneWidget);
      expect(find.text('换个日期，或者点上面的「清除」看全部'), findsOneWidget);
    });

    testWidgets('改日期筛选后列表回到顶部', (tester) async {
      final db = Db.forTesting(sqlite3.openInMemory());
      addTearDown(db.close);
      db.setSetting('autoReadOnView', '0');
      final feed = db.addFeed(url: 'https://x.com/f', title: 'X');
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      db.insertArticles(
        feed,
        List.generate(
          70,
          (i) => ParsedItem(
            guid: 't$i',
            title: '今天 $i',
            publishedAt: DateTime(
              today.year,
              today.month,
              today.day,
              12,
            ).subtract(Duration(minutes: i)),
          ),
        ),
        now: () => today.millisecondsSinceEpoch,
      );
      db.insertArticles(
        feed,
        [
          ParsedItem(
            guid: 'y',
            title: '昨天唯一一篇',
            publishedAt: DateTime(today.year, today.month, today.day - 1, 9),
          ),
        ],
        now: () => today.millisecondsSinceEpoch,
      );

      await pumpList(tester, db);
      await tester.drag(find.byType(ListView), const Offset(0, -1500));
      await tester.pumpAndSettle();
      final scrollable = find.byType(Scrollable).first;
      expect(
        tester.state<ScrollableState>(scrollable).position.pixels,
        greaterThan(300),
        reason: '先确认真的滚下去了',
      );

      ProviderScope.containerOf(
            tester.element(find.byType(ArticleList)),
          ).read(dateFilterProvider.notifier).setDay(
            DateTime(today.year, today.month, today.day - 1),
          );
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(scrollable).position.pixels,
        0,
        reason: '日期筛选变了就是一份新列表，应回到顶部',
      );
      expect(find.text('昨天唯一一篇'), findsOneWidget);
    });

    testWidgets('手机上日期选择用系统日期选择器，不弹小屏挤坏的 Forui 日历', (tester) async {
      final db = makeDb();
      addTearDown(db.close);
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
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
              home: Scaffold(
                body: ArticleList(selectedId: null, onOpen: (_) {}),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('date-filter-button')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('选择日期'), findsNWidgets(2));
      await tester.tap(find.text('选择日期').first);
      await tester.pumpAndSettle();
      expect(find.text('选择开始日期'), findsOneWidget);
      expect(find.byType(DatePickerDialog), findsOneWidget);

      final now = DateTime.now();
      await tester.tap(find.text('15').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(DatePickerDialog),
          matching: find.text('确定'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('date-filter-dialog-apply')));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ArticleList)),
      );
      expect(
        container.read(dateFilterProvider).from,
        DateTime(now.year, now.month, 15),
      );
    });
  });
}
