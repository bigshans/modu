import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/models.dart';
import 'package:modu/services/feed_identity.dart';
import 'package:modu/services/opml.dart';
import 'package:sqlite3/sqlite3.dart';

/// 「同一个订阅」的判定：同一个源的不同写法不能当成两个
void main() {
  Feed feed(int id, String url, {String? title, String? rsshubBase}) => Feed(
    id: id,
    url: url,
    title: title ?? 'T$id',
    addedAt: 0,
    rsshubBase: rsshubBase,
  );

  group('地址归一', () {
    test('协议、大小写、默认端口、末尾斜杠、www 都不影响', () {
      const base = 'https://example.com/feed';
      final key = feedIdentity(base);
      expect(feedIdentity('http://example.com/feed'), key);
      expect(feedIdentity('https://EXAMPLE.com/feed'), key);
      expect(feedIdentity('https://www.example.com/feed'), key);
      expect(feedIdentity('https://example.com:443/feed/'), key);
      expect(feedIdentity('http://example.com:80//feed'), key);
      expect(feedIdentity('https://example.com/feed#top'), key);
      expect(feedIdentity('  https://example.com/feed  '), key);
    });

    test('不同路径 / query 仍然是不同的源', () {
      expect(feedIdentity('https://a.com/feed'), isNot(feedIdentity('https://a.com/feed.xml')));
      expect(feedIdentity('https://a.com/feed'), isNot(feedIdentity('https://a.com/feed?format=rss')));
      expect(feedIdentity('https://a.com/feed'), isNot(feedIdentity('https://b.com/feed')));
    });

    test('非默认端口要保留', () {
      expect(feedIdentity('https://a.com:8443/feed'), isNot(feedIdentity('https://a.com/feed')));
      expect(feedIdentity('https://a.com:8443/feed/'), feedIdentity('http://a.com:8443/feed'));
    });
  });

  group('在本机订阅里认同一个源', () {
    test('末尾斜杠 / http 变体的本地订阅能被认出来', () {
      final local = [feed(1, 'https://a.com/feed/'), feed(2, 'http://b.com/rss')];
      expect(matchFeed(local, 'https://a.com/feed')?.id, 1);
      expect(matchFeed(local, 'https://b.com/rss')?.id, 2);
      expect(matchFeed(local, 'https://c.com/rss'), isNull);
    });

    test('RSSHub：换了实例地址但路由一样，还是同一个订阅', () {
      final local = [feed(1, 'https://my.hub/sspai/daily', rsshubBase: 'https://my.hub')];
      expect(matchFeed(local, 'https://my.hub/sspai/daily')?.id, 1);
      expect(matchFeed(local, 'https://my.hub/sspai/daily/')?.id, 1);
      expect(matchFeed(local, 'https://my.hub/other/route'), isNull);
      // 不在已知实例下时不能按路由瞎认
      expect(matchFeed(local, 'https://other.com/sspai/daily'), isNull);
    });
  });

  group('导入时也按归一后的地址去重', () {
    OpmlEntry entry(String url, {String title = 'T'}) => OpmlEntry(title: title, xmlUrl: url);

    test('同一批里 http/https、带不带斜杠只算一条', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      db.addFeed(url: 'https://a.com/feed/', title: 'A');

      final r = importOpmlEntries(db, [
        entry('https://a.com/feed'),
        entry('http://a.com/feed'),
        entry('https://b.com/feed'),
        entry('https://b.com/feed/'),
      ]);
      expect(r.added, 1, reason: '只有一个真正的新源');
      expect(r.skipped, 3);
      expect(db.feeds().map((f) => f.url), ['https://a.com/feed/', 'https://b.com/feed']);
      db.close();
    });

    test('merge 模式对变体地址也按时间取新的', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      final id = db.addFeed(url: 'https://a.com/feed', title: '本地');
      final localAt = db.feed(id)!.updatedAt!;

      final r = importOpmlEntries(db, [
        OpmlEntry(title: '对方', xmlUrl: 'http://a.com/feed/', updatedAt: localAt + 1000),
      ], merge: true);
      expect(r.updated, 1);
      expect(db.feed(id)!.title, '对方');
      db.close();
    });
  });
}
