import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Db db;
  late int readId;
  late int unreadId;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(feedId, [
      ParsedItem(guid: 'a', title: '读过的', contentHtml: '<p>${'读过的正文 ' * 60}</p>'),
      ParsedItem(guid: 'b', title: '没读的', contentHtml: '<p>${'没读的正文 ' * 60}</p>'),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final rows = db.articles();
    readId = rows.firstWhere((a) => a.title == '读过的').id;
    unreadId = rows.firstWhere((a) => a.title == '没读的').id;

    final blocks = [
      const Block(kind: BlockKind.paragraph, html: '<p>正文</p>', text: '正文'),
    ];
    db.saveBlocks(readId, blocks, ContentSource.feed);
    db.saveBlocks(unreadId, blocks, ContentSource.feed);
    db.saveTranslation(readId, 0, 'zh-CN', 'h', '读过的译文', source: ContentSource.feed);
    db.saveTranslation(unreadId, 0, 'zh-CN', 'h', '没读的译文', source: ContentSource.feed);
    db.saveTitleTranslation(readId, '读过标题译文');
    db.saveTitleTranslation(unreadId, '没读标题译文');
    db.markRead(readId, true);
  });

  tearDown(() => db.close());

  test('能算出各类缓存占用', () {
    final usage = db.cacheUsage();
    expect(usage.articles, 2);
    expect(usage.database, greaterThan(0));
    expect(usage.content, greaterThan(0));
    expect(usage.translations, greaterThan(0));
  });

  test('清理已读正文：只动已读的文章', () {
    final n = db.clearReadArticleContent();
    expect(n, 1);
    expect(db.article(readId)!.hasFeedBlocks, isFalse);
    expect(db.article(unreadId)!.hasFeedBlocks, isTrue, reason: '未读内容不能碰');
  });

  test('清理已读译文：正文译文和列表译文一起清，未读不受影响', () {
    db.clearReadArticleTranslations();
    expect(db.translationsFor(readId, 'zh-CN', source: ContentSource.feed), isEmpty);
    expect(db.article(readId)!.titleTr, isNull);
    expect(db.translationsFor(unreadId, 'zh-CN', source: ContentSource.feed), isNotEmpty);
    expect(db.article(unreadId)!.titleTr, '没读标题译文');
  });

  test('清理后占用会下降', () {
    final before = db.cacheUsage();
    db.clearReadArticleContent();
    db.clearReadArticleTranslations();
    final after = db.cacheUsage();
    expect(after.content, lessThan(before.content));
    expect(after.translations, lessThan(before.translations));
  });
}
