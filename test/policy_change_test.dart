import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('改抓取策略后旧正文失效，下次会按新策略重来', () {
    final db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/f', title: '源');
    db.insertArticles(feedId, [
      ParsedItem(guid: 'g', title: 't', contentHtml: '<p>${'原文段落。' * 30}</p>')
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;
    db.saveBlocks(id, const [Block(kind: BlockKind.paragraph, html: '<p>a</p>', text: '缓存的正文')], ContentSource.feed);
    db.saveTranslation(id, 0, 'zh-CN', 'h', '旧译文', source: ContentSource.feed);
    expect(db.article(id)!.hasFeedBlocks, isTrue);

    db.clearFeedContent(feedId);

    final after = db.article(id)!;
    expect(after.hasFeedBlocks, isFalse);
    expect(after.hasWebBlocks, isFalse);
    expect(after.snippet, isNull);
    expect(db.translationsFor(id, 'zh-CN', source: ContentSource.feed), isEmpty);
    db.close();
  });
}
