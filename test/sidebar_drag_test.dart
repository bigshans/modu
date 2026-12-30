import 'package:flutter/foundation.dart';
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
  late Db db;
  late int feedId;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    db.createFolder('科技');
    db.createFolder('设计');
    feedId = db.addFeed(url: 'https://x.com/f', title: '小众源', folder: '科技');
  });

  tearDown(() => db.close());

  Future<void> pumpSidebar(WidgetTester tester) async {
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
          home: const Scaffold(
            body: SizedBox(width: 280, height: 620, child: Sidebar()),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('选中高亮从上一项弹簧滑到新选中项，首次进入不滑', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await pumpSidebar(tester);
      Rect rowRect(String label) => tester.getRect(find.ancestor(
            of: find.text(label),
            matching: find.byType(NavRow),
          ));
      Rect highlightRect() => tester.getRect(
            find.byKey(const ValueKey('nav:highlight')),
          );

      // 首次进入直接落在默认选中项「全部文章」上，无动画
      final allRow = rowRect('全部文章');
      var hl = highlightRect();
      expect(hl.top, closeTo(allRow.top + 1, 0.5));
      expect(hl.height, closeTo(allRow.height - 2, 0.5));

      final unreadRow = rowRect('未读');
      await tester.tap(find.text('未读'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      // 动画途中：高亮在旧行和新行之间，不是瞬间跳过去
      hl = highlightRect();
      expect(hl.top, greaterThan(unreadRow.top + 1 + 0.5));
      expect(hl.top, lessThan(allRow.top + 1 - 0.5));

      await tester.pumpAndSettle();
      hl = highlightRect();
      expect(hl.top, closeTo(unreadRow.top + 1, 0.5));
      expect(hl.height, closeTo(unreadRow.height - 2, 0.5));

      // 点「收藏」也一样滑过去并落位
      final starRow = rowRect('收藏');
      await tester.tap(find.text('收藏'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      hl = highlightRect();
      expect(hl.top, greaterThan(unreadRow.top + 1 + 0.5));
      expect(hl.top, lessThan(starRow.top + 1 - 0.5));
      await tester.pumpAndSettle();
      expect(highlightRect().top, closeTo(starRow.top + 1, 0.5));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('滚动时高亮紧贴选中行', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      for (var i = 0; i < 12; i++) {
        db.addFeed(url: 'https://x.com/$i', title: '订阅源 $i', folder: '科技');
      }
      await pumpSidebar(tester);
      await tester.tap(find.text('未读'));
      await tester.pumpAndSettle();
      final row = find.ancestor(
        of: find.text('未读'),
        matching: find.byType(NavRow),
      );
      final before = tester.getRect(row).top -
          tester.getRect(find.byKey(const ValueKey('nav:highlight'))).top;
      tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .jumpTo(160);
      await tester.pumpAndSettle();
      final after = tester.getRect(row).top -
          tester.getRect(find.byKey(const ValueKey('nav:highlight'))).top;
      expect(after, closeTo(before, 0.5));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('把订阅拖到另一个文件夹上就移过去', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await pumpSidebar(tester);
      expect(db.feed(feedId)!.folder, '科技');

      final gesture = await tester.startGesture(tester.getCenter(find.text('小众源')));
      await tester.pump(const Duration(milliseconds: 60));
      await gesture.moveTo(tester.getCenter(find.text('设计')));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(db.feed(feedId)!.folder, '设计');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('拖到另一个订阅上就插到它前面', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      final b = db.addFeed(url: 'https://x.com/b', title: '备选源', folder: '科技');
      db.addFeed(url: 'https://x.com/c', title: '压轴源', folder: '科技');
      await pumpSidebar(tester);

      List<String> order() => [
            for (final f in db.feeds())
              if (f.folder == '科技') f.title,
          ];
      expect(order(), ['小众源', '备选源', '压轴源']);

      // 把最后一条拖到第一条头上
      final gesture = await tester.startGesture(tester.getCenter(find.text('压轴源')));
      await tester.pump(const Duration(milliseconds: 60));
      await gesture.moveTo(tester.getCenter(find.text('小众源')));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(order(), ['压轴源', '小众源', '备选源']);
      expect(db.feed(b)!.folder, '科技');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('拖到另一个文件夹的订阅上：换组并插到它前面', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      final design = db.addFeed(url: 'https://x.com/d', title: '设计源', folder: '设计');
      await pumpSidebar(tester);

      final gesture = await tester.startGesture(tester.getCenter(find.text('小众源')));
      await tester.pump(const Duration(milliseconds: 60));
      await gesture.moveTo(tester.getCenter(find.text('设计源')));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();

      final moved = db.feed(feedId)!;
      expect(moved.folder, '设计');
      final designOrder = [
        for (final f in db.feeds())
          if (f.folder == '设计') f.id,
      ];
      expect(designOrder.indexOf(feedId), 0, reason: '插到目标前面');
      expect(designOrder, contains(design));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('拖到「未分类」就不在文件夹里了', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await pumpSidebar(tester);

      final gesture = await tester.startGesture(tester.getCenter(find.text('小众源')));
      await tester.pump(const Duration(milliseconds: 60));
      await gesture.moveTo(tester.getCenter(find.text('未分类')));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(db.feed(feedId)!.folder, isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('手机侧栏文件夹行尾只留一个菜单入口，不再多占一列', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await pumpSidebar(tester);
      final row = find.ancestor(
        of: find.text('科技'),
        matching: find.byType(NavRow),
      );
      expect(
        find.descendant(of: row, matching: find.byIcon(FLucideIcons.chevronDown)),
        findsNothing,
      );
      expect(
        find.descendant(of: row, matching: find.byIcon(FLucideIcons.ellipsis)),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(of: row, matching: find.byIcon(FLucideIcons.ellipsis)),
      );
      await tester.pumpAndSettle();
      expect(find.text('重命名文件夹'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('手机上长按文件夹也能拖动排序', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      db.createFolder('读书');
      await pumpSidebar(tester);
      expect(db.folderNames(), ['科技', '设计', '读书']);

      final target = tester.getRect(find.text('科技'));
      final gesture = await tester.startGesture(tester.getCenter(find.text('读书')));
      await tester.pump(const Duration(milliseconds: 650));
      await gesture.moveTo(Offset(target.center.dx, target.top + 4));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(db.folderNames(), ['读书', '科技', '设计']);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('拖文件夹能调整顺序：放到目标上半部/下半部', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      db.createFolder('读书');
      await pumpSidebar(tester);
      expect(db.folderNames(), ['科技', '设计', '读书']);

      // 把「读书」拖到「科技」上半部：插到最前
      final target = tester.getRect(find.text('科技'));
      final gesture = await tester.startGesture(tester.getCenter(find.text('读书')));
      await tester.pump(const Duration(milliseconds: 60));
      await gesture.moveTo(Offset(target.center.dx, target.top + 4));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(db.folderNames(), ['读书', '科技', '设计']);

      // 把「读书」拖到「设计」下半部：放到最后
      final target2 = tester.getRect(find.text('设计'));
      final gesture2 = await tester.startGesture(tester.getCenter(find.text('读书')));
      await tester.pump(const Duration(milliseconds: 60));
      await gesture2.moveTo(Offset(target2.center.dx, target2.bottom - 2));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture2.up();
      await tester.pumpAndSettle();
      expect(db.folderNames(), ['科技', '设计', '读书']);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
