import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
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
  late Db db;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    // 这些用例测的是悬停 UI，关掉「浏览到即已读」免得文章被自动标掉
    db.setSetting('autoReadOnView', '0');
    final feedId = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(feedId, [
      ParsedItem(
        guid: 'g',
        title: 'English Title',
        url: 'https://x.com/a',
        summaryHtml: '<p>body text here.</p>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
  });

  tearDown(() => db.close());

  Future<void> pumpList(WidgetTester tester) async {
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
  }

  testWidgets('状态标记固定在标题前，悬停不出行内按钮', (tester) async {
    await pumpList(tester);
    // 未读圆点在标题前面，不靠悬停
    expect(
      find
          .byType(Icon)
          .evaluate()
          .any((e) => (e.widget as Icon).icon == Icons.star_rounded),
      isFalse,
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('English Title')));
    await tester.pumpAndSettle();

    // 行内不再有收藏/已读按钮（交给右键菜单和键盘）
    expect(find.byTooltip('收藏'), findsNothing);
    expect(find.byTooltip('标为已读'), findsNothing);
  });

  testWidgets('悬停时整行高度和文字位置都不变', (tester) async {
    await pumpList(tester);
    final rowKey = ValueKey(db.articles().first.id);
    final heightBefore = tester.getSize(find.byKey(rowKey));
    final rectBefore = tester.getRect(find.byKey(rowKey));
    final feedTitleBefore = tester.getRect(find.text('X'));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('English Title')));
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byKey(rowKey)),
      heightBefore,
      reason: '悬停不能改变行高，否则列表会抖',
    );
    expect(tester.getRect(find.byKey(rowKey)), rectBefore);
    expect(tester.getRect(find.text('X')), feedTitleBefore, reason: '文字不能左右跳');
  });

  /// 平台覆盖必须在测试体结束前还原，否则 flutter_test 会报「debug 变量被改动」
  Future<void> onLinux(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  testWidgets('右键弹出桌面菜单', (tester) async {
    await onLinux(() async {
      await pumpList(tester);
      await tester.tap(
        find.text('English Title'),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();

      expect(find.text('在浏览器打开'), findsOneWidget);
      expect(find.text('内嵌阅读'), findsOneWidget);
      expect(find.text('复制链接'), findsOneWidget);
      expect(find.text('标为已读'), findsWidgets);
    });
  });

  testWidgets('长按列表项弹出和右键同一套动作', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await pumpList(tester);
      await tester.longPress(find.text('English Title'));
      await tester.pumpAndSettle();

      for (final label in [
        '打开',
        '标为已读',
        '收藏',
        '分享',
        '内嵌阅读',
        '复制链接',
        '在浏览器打开',
        '更新此订阅',
      ]) {
        expect(find.text(label), findsOneWidget, reason: '长按面板也要有「$label」');
      }

      await tester.tap(find.text('标为已读'));
      await tester.pumpAndSettle();
      expect(db.articles().single.read, isTrue);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('右键菜单里点收藏会写库', (tester) async {
    await onLinux(() async {
      await pumpList(tester);
      await tester.tap(
        find.text('English Title'),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('收藏'));
      await tester.pumpAndSettle();

      expect(db.articles().single.starred, isTrue);
    });
  });
}
