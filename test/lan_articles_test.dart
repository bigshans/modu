import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/services/lan_payload.dart';
import 'package:modu/services/lan_sync.dart';
import 'package:modu/services/opml.dart';
import 'package:sqlite3/sqlite3.dart';

/// 局域网同步文章 / 已读 / 收藏
void main() {
  Db newDb() => Db.forTesting(sqlite3.openInMemory());

  /// 订阅和内容分开同步，这里一次跑完
  ({ImportResult feeds, ({int added, int updated}) content}) applyAll(
    Db db,
    LanBundle bundle, {
    Set<String>? content,
    bool starred = true,
  }) {
    final feeds = LanSyncClient.applySubscriptions(db, bundle.feeds);
    final articles = LanSyncClient.applyContent(
      db,
      bundle.feeds,
      LanContentPick(
        contentUrls: content ?? {for (final f in bundle.feeds) f.url},
        starred: starred,
      ),
    );
    return (feeds: feeds, content: articles);
  }

  int addArticle(
    Db db,
    int feedId, {
    required String guid,
    required String title,
    String? content,
    bool read = false,
    bool starred = false,
  }) {
    final ids = <int>[];
    db.insertArticles(
      feedId,
      [ParsedItem(guid: guid, title: title, contentHtml: content)],
      now: () => 1000,
      onInserted: ids.add,
    );
    final id = ids.single;
    if (read) db.markRead(id, true);
    if (starred) db.setStarred(id, true);
    return id;
  }

  group('载荷编解码', () {
    test('文章、已读、收藏原样往返', () {
      final db = newDb();
      final feedId = db.addFeed(url: 'https://a.com/feed', title: 'A');
      addArticle(db, feedId, guid: 'g1', title: '第一篇', content: '<p>hi</p>', starred: true);

      final json = LanBundle.fromDb(db).encode();
      final back = LanBundle.decode(json);
      expect(back.feeds, hasLength(1));
      final a = back.feeds.single.articles.single;
      expect(a.guid, 'g1');
      expect(a.title, '第一篇');
      expect(a.contentHtml, '<p>hi</p>');
      expect(a.starred, isTrue);
      expect(a.read, isFalse);

      // OPML 也能当「只有订阅」的载荷读
      final opmlOnly = LanBundle.decode(
        '<?xml version="1.0"?><opml version="2.0"><body>'
        '<outline type="rss" text="A" xmlUrl="https://a.com/feed"/>'
        '</body></opml>',
      );
      expect(opmlOnly.feeds.single.url, 'https://a.com/feed');
      expect(opmlOnly.feeds.single.articles, isEmpty);
      db.close();
    });
  });

  group('两台设备之间', () {
    test('A 分享 → B 收下：文章正文、已读、收藏都过去', () async {
      final dbA = newDb();
      final fA = dbA.addFeed(url: 'https://a.com/feed', title: 'A');
      addArticle(dbA, fA, guid: 'g1', title: '已读并收藏', content: '<p>正文</p>',
          read: true, starred: true);
      addArticle(dbA, fA, guid: 'g2', title: '未读');

      final server = LanSyncServer(dbA);
      await server.start();
      addTearDown(server.stop);
      final url = 'http://127.0.0.1:${server.port}/${server.code}';

      final dbB = newDb();
      final bundle = await LanSyncClient.fetchBundle(url);
      expect(bundle.feeds.single.articles, hasLength(2));
      expect(dbB.feeds(), isEmpty, reason: '看一眼不动本机库');

      final r = applyAll(dbB, bundle);
      expect(r.feeds.added, 1);
      expect(r.content.added, 2);

      final feedB = dbB.feeds().single;
      expect(feedB.url, 'https://a.com/feed');
      final arts = dbB.articles(feedId: feedB.id, limit: 10);
      final g1 = arts.firstWhere((a) => a.guid == 'g1');
      expect(g1.read, isTrue);
      expect(g1.starred, isTrue);
      expect(g1.contentHtml, '<p>正文</p>');
      final g2 = arts.firstWhere((a) => a.guid == 'g2');
      expect(g2.read, isFalse);
      expect(g2.starred, isFalse);
      dbA.close();
      dbB.close();
    });

    test('同一篇文章再同步：已读/收藏只并集，不覆盖本地正文', () async {
      final dbA = newDb();
      final fA = dbA.addFeed(url: 'https://a.com/feed', title: 'A');
      addArticle(dbA, fA, guid: 'g1', title: '对方标题', content: '<p>对方的</p>', starred: true);

      final dbB = newDb();
      final fB = dbB.addFeed(url: 'https://a.com/feed', title: 'B 的标题');
      final id = addArticle(dbB, fB, guid: 'g1', title: '本地标题',
          content: '<p>本地更好</p>', read: true);

      final bundle = LanBundle.fromDb(dbA);
      final r = applyAll(dbB, bundle);
      expect(r.content.added, 0);
      expect(r.content.updated, 1, reason: '收藏从对方并进来');

      final a = dbB.article(id)!;
      expect(a.read, isTrue, reason: '本地已读不能被对方改回未读');
      expect(a.starred, isTrue, reason: '对方收藏了就算收藏');
      expect(a.contentHtml, '<p>本地更好</p>', reason: '本地正文不被覆盖');
      expect(a.title, '本地标题', reason: '文章标题以本地为准');
      dbA.close();
      dbB.close();
    });

    test('不勾收藏：已读照样合并，收藏不动', () async {
      final dbA = newDb();
      final fA = dbA.addFeed(url: 'https://a.com/feed', title: 'A');
      addArticle(dbA, fA, guid: 'g1', title: 'T', read: true, starred: true);

      final dbB = newDb();
      final r = applyAll(dbB, LanBundle.fromDb(dbA), starred: false);
      expect(r.content.added, 1);
      final a = dbB.articles(limit: 10).single;
      expect(a.read, isTrue, reason: '已读状态总是合并');
      expect(a.starred, isFalse, reason: '收藏被单独关掉了');
      dbA.close();
      dbB.close();
    });

    test('同一个包再导一次不会重复，文章按 guid 合并', () async {
      final dbA = newDb();
      final fA = dbA.addFeed(url: 'https://a.com/feed', title: 'A');
      addArticle(dbA, fA, guid: 'g1', title: 'T', content: '<p>一段够长的正文</p>');
      final bundle = LanBundle.fromDb(dbA);

      final dbB = newDb();
      final first = applyAll(dbB, bundle);
      expect(first.content.added, 1);
      expect(dbB.articles(limit: 10), hasLength(1));

      final second = applyAll(dbB, bundle);
      expect(second.content.added, 0);
      expect(second.content.updated, 0);
      expect(dbB.articles(limit: 10), hasLength(1), reason: '按 guid 去重，不会插两份');
      dbA.close();
      dbB.close();
    });

    test('订阅地址写法不同也算同一个订阅，文章落在它下面', () async {
      final dbA = newDb();
      final fA = dbA.addFeed(url: 'https://a.com/feed/', title: 'A');
      addArticle(dbA, fA, guid: 'g1', title: 'T', starred: true);

      final dbB = newDb();
      dbB.addFeed(url: 'http://a.com/feed', title: 'B 里的 A');
      final r = applyAll(dbB, LanBundle.fromDb(dbA));
      expect(r.feeds.added, 0, reason: '归一后是同一个订阅');
      expect(r.content.added, 1);
      expect(dbB.feeds(), hasLength(1));
      expect(dbB.articles(limit: 10).single.starred, isTrue);
      dbA.close();
      dbB.close();
    });
  });

  test('老版本只回 OPML：新客户端照样能用，只是没有文章', () async {
    final db = newDb();
    db.addFeed(url: 'https://a.com/feed', title: 'A');
    final server = LanSyncServer(db);
    await server.start();
    addTearDown(server.stop);

    // 不带 JSON Accept，就是老客户端的请求
    final client = HttpClient();
    addTearDown(client.close);
    final req = await client.getUrl(
      Uri.parse('http://127.0.0.1:${server.port}/${server.code}'),
    );
    final res = await req.close();
    final body = await res.transform(utf8.decoder).join();
    expect(res.headers.contentType?.mimeType, contains('opml'));
    final bundle = LanBundle.decode(body);
    expect(bundle.feeds.single.url, 'https://a.com/feed');
    expect(bundle.feeds.single.articles, isEmpty);
    db.close();
  });
}
