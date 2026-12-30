import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_view.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('滚到深处才出现回到顶部按钮，点了回顶部', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoTranslate', '0');
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(
        guid: 'a',
        title: 'Long Article',
        url: 'https://x.com/a',
        contentHtml: '<p>${'正文段落内容很长。' * 400}</p>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;

    tester.view.physicalSize = const Size(800, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(body: ReaderView(articleId: id, showHeader: true)),
      ),
    ));
    await tester.pumpAndSettle();

    // 顶部时按钮不可点（透明度 0）
    expect(find.byTooltip('回到顶部').hitTestable(), findsNothing);

    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -1400));
    await tester.pumpAndSettle();

    expect(find.byTooltip('回到顶部').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('回到顶部'));
    await tester.pumpAndSettle();

    // 回到顶部后按钮重新隐藏
    expect(find.byTooltip('回到顶部').hitTestable(), findsNothing);
    db.close();
  });
}
