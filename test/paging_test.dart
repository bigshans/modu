import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Db db;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/feed', title: '测试源');
    // 250 篇，时间递减，模拟一个已经积累了很久的订阅库
    final now = DateTime.now().millisecondsSinceEpoch;
    db.insertArticles(
      feedId,
      List.generate(
        250,
        (i) => ParsedItem(
          guid: 'g$i',
          title: '文章 $i',
          url: 'https://x.com/$i',
          publishedAt: DateTime.fromMillisecondsSinceEpoch(now - i * 60000),
          summaryHtml: '<p>摘要 $i</p>',
        ),
      ),
      now: () => now,
    );
  });

  tearDown(() => db.close());

  test('单页只取 limit 条，顺序稳定', () {
    final page1 = db.articles(limit: 60, offset: 0);
    expect(page1, hasLength(60));
    expect(page1.first.title, '文章 0');
    expect(page1.last.title, '文章 59');

    final page2 = db.articles(limit: 60, offset: 60);
    expect(page2, hasLength(60));
    expect(page2.first.title, '文章 60');

    // 两页没有重叠
    final ids = {...page1.map((a) => a.id)}..addAll(page2.map((a) => a.id));
    expect(ids, hasLength(120));
  });

  test('count 与分页口径一致', () {
    expect(db.countArticles(), 250);
    expect(db.countArticles(unreadOnly: true), 250);

    db.markAllRead();
    expect(db.countArticles(unreadOnly: true), 0);
    expect(db.countArticles(), 250);
  });

  test('最后一页不满时不会多给，也不会越界', () {
    final tail = db.articles(limit: 60, offset: 240);
    expect(tail, hasLength(10));
    expect(db.articles(limit: 60, offset: 250), isEmpty);
  });

  test('按订阅源 / 收藏过滤时 count 同步变化', () {
    final feedId = db.feeds().first.id;
    final some = db.articles(feedId: feedId, limit: 5);
    expect(some, hasLength(5));
    expect(db.countArticles(feedId: feedId), 250);
    expect(db.countArticles(feedId: feedId, starredOnly: true), 0);

    db.setStarred(some.first.id, true);
    expect(db.countArticles(feedId: feedId, starredOnly: true), 1);
    expect(db.articles(starredOnly: true, limit: 10), hasLength(1));
  });

  test('分页 + 搜索同时生效', () {
    expect(db.countArticles(query: '文章 1'), greaterThan(0));
    final found = db.articles(query: '文章 1', limit: 10);
    expect(found.length, lessThanOrEqualTo(10));
    expect(found.every((a) => a.title.contains('文章 1')), isTrue);
  });
}
