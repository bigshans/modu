import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_view.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('窄屏两套正文都在时，工具栏不挤爆、摘要和来源切换直接可见', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoTranslate', '0');
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(
        guid: 'a',
        title: 'An Article',
        url: 'https://x.com/a',
        contentHtml: '<p>${'feed body text. ' * 30}</p>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;

    const blocks = [Block(kind: BlockKind.paragraph, html: '<p>正文</p>', text: '正文内容')];
    db.saveBlocks(id, blocks, ContentSource.feed);
    db.saveBlocks(id, blocks, ContentSource.web);
    db.setContentSource(id, ContentSource.web);

    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: ReaderView(articleId: id, showHeader: true, onBack: () {}),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // 工具栏没撑破（有 overflow 的话测试会直接报异常）
    expect(tester.takeException(), isNull);

    // 窄屏常用入口不再藏进「更多」：底部操作条有 AI 摘要，
    // 来源切换直接摆在标题下的 chips 行里
    expect(find.byTooltip('摘要'), findsOneWidget);
    expect(find.byTooltip('翻译'), findsOneWidget);
    expect(find.byTooltip('抓取'), findsOneWidget);
    expect(find.byTooltip('收藏'), findsOneWidget);
    expect(find.byTooltip('看订阅原文'), findsOneWidget);
    expect(find.byTooltip('看网页抓取的正文'), findsOneWidget);

    // 来源切换在标题下常驻，不用先点开「更多」
    expect(find.text('订阅'), findsOneWidget);
    expect(find.text('网页'), findsOneWidget);

    db.close();
  });
}
