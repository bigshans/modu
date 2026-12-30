import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('设置里显示缓存占用，能清理已读正文', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(feedId, [
      ParsedItem(guid: 'a', title: '读过的', contentHtml: '<p>${'读过的正文 ' * 60}</p>'),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;
    db.saveBlocks(id, const [
      Block(kind: BlockKind.paragraph, html: '<p>x</p>', text: 'x'),
    ], ContentSource.feed);
    db.markRead(id, true);
    expect(db.article(id)!.hasFeedBlocks, isTrue);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: const MaterialApp(home: SettingsPage()),
    ));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('存储'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('存储'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('清理已读正文'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('正文缓存'), findsOneWidget);
    expect(find.text('图片缓存'), findsOneWidget);

    // 设置页比视口高，滚到可见再点，否则会点到屏幕外
    await tester.ensureVisible(find.text('清理已读正文'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清理已读正文'));
    await tester.pumpAndSettle();
    expect(db.article(id)!.hasFeedBlocks, isFalse);
    db.close();
  });
}
