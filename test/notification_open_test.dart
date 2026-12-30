import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:modu/ui/home_page.dart';
import 'package:modu/ui/reader_view.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('latestArticle 取最新的一篇', () {
    final db = Db.forTesting(sqlite3.openInMemory());
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [ParsedItem(guid: 'a', title: '旧文章')], now: () => 1000);
    db.insertArticles(fid, [ParsedItem(guid: 'b', title: '新文章')], now: () => 2000);

    expect(db.latestArticle()?.title, '新文章');
    db.close();
  });

  testWidgets('点通知跳到最新一篇（手机）', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoReadOnView', '0');
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [ParsedItem(guid: 'a', title: '旧文章', summaryHtml: '<p>旧</p>')],
        now: () => 1000);
    db.insertArticles(fid, [ParsedItem(guid: 'b', title: '新文章', summaryHtml: '<p>新</p>')],
        now: () => 2000);

    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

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
          home: const HomePage(),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byType(ReaderView), findsNothing, reason: '正常进来不该自动开阅读页');

    // 等价于点了一下「有 N 篇新文章」的通知
    final container = ProviderScope.containerOf(tester.element(find.byType(HomePage)));
    container.read(openLatestRequestProvider.notifier).request();
    await tester.pumpAndSettle();

    expect(find.byType(ReaderView), findsOneWidget);
    expect(find.text('新文章'), findsWidgets, reason: '打开的应该是最新那篇');
    db.close();
  });
}
