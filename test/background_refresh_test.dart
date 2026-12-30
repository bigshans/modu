import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/background_refresh.dart';
import 'package:modu/services/notifications.dart';
import 'package:sqlite3/sqlite3.dart';

/// 后台更新（WorkManager 那一路）真正干活的那段逻辑。
/// 平台调度本身（15 分钟周期、进程被杀也照跑）只能在真机上看，这里管的是
/// 「醒来之后该拉谁、拉完入库、要不要通知」。
void main() {
  const rss = '''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0"><channel>
  <title>测试源</title>
  <link>http://127.0.0.1/</link>
  <item><title>第一篇</title><guid>g1</guid><link>http://127.0.0.1/1</link></item>
  <item><title>第二篇</title><guid>g2</guid><link>http://127.0.0.1/2</link></item>
</channel></rss>''';

  late HttpServer server;
  late String feedUrl;
  late int hits;

  setUp(() async {
    hits = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    feedUrl = 'http://127.0.0.1:${server.port}/feed';
    server.listen((req) {
      hits++;
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType('application', 'rss', charset: 'utf-8')
        ..write(rss);
      unawaited(req.response.close());
    });
  });

  tearDown(() => server.close(force: true));

  /// 直接拿裸库改 last_fetched_at：updateFeedFetch 永远写「现在」，造不出旧数据
  ({Db db, Database raw}) open() {
    final raw = sqlite3.openInMemory();
    return (db: Db.forTesting(raw), raw: raw);
  }

  test('到期的才拉，拉完入库', () async {
    final (:db, :raw) = open();
    final id = db.addFeed(url: feedUrl, title: '测试源');
    raw.execute('UPDATE feeds SET last_fetched_at = 0 WHERE id = ?', [id]);
    db.setSetting('refreshInterval', '60');
    db.setSetting('notifyUpdates', '0');

    expect(await BackgroundRefresh.run(db), 2);
    expect(hits, 1);
    expect(raw.select('SELECT COUNT(*) AS n FROM articles').first['n'], 2);

    // 再跑一次：刚拉过，不到期，不该再打网络
    expect(await BackgroundRefresh.run(db), 0);
    expect(hits, 1, reason: '没到期就不该再请求');
  });

  test('全局设成只手动时不动', () async {
    final (:db, :raw) = open();
    db.addFeed(url: feedUrl, title: '测试源');
    raw.execute('UPDATE feeds SET last_fetched_at = 0');
    db.setSetting('refreshInterval', '0');
    db.setSetting('notifyUpdates', '0');

    expect(await BackgroundRefresh.run(db), 0);
    expect(hits, 0);
  });

  test('订阅自己的间隔优先于全局', () async {
    final (:db, :raw) = open();
    final id = db.addFeed(url: feedUrl, title: '测试源');
    raw.execute('UPDATE feeds SET last_fetched_at = 0, refresh_interval = 0 WHERE id = ?', [id]);
    db.setSetting('refreshInterval', '15');
    db.setSetting('notifyUpdates', '0');

    expect(await BackgroundRefresh.run(db), 0, reason: '这个源设成只手动');
    expect(hits, 0);
  });

  test('有新文章且开了通知才弹', () async {
    final shown = <int>[];
    Notifications.debugOnShow = (added, _) => shown.add(added);
    addTearDown(() => Notifications.debugOnShow = null);

    final (:db, :raw) = open();
    db.addFeed(url: feedUrl, title: '测试源');
    raw.execute('UPDATE feeds SET last_fetched_at = 0');
    db.setSetting('refreshInterval', '60');
    db.setSetting('notifyUpdates', '1');

    expect(await BackgroundRefresh.run(db), 2);
    expect(shown, [2]);
  });

  test('关掉通知就不弹', () async {
    final shown = <int>[];
    Notifications.debugOnShow = (added, _) => shown.add(added);
    addTearDown(() => Notifications.debugOnShow = null);

    final (:db, :raw) = open();
    db.addFeed(url: feedUrl, title: '测试源');
    raw.execute('UPDATE feeds SET last_fetched_at = 0');
    db.setSetting('refreshInterval', '60');
    db.setSetting('notifyUpdates', '0');

    expect(await BackgroundRefresh.run(db), 2);
    expect(shown, isEmpty);
  });

  test('一个源坏了不影响整轮，也不把异常抛出去', () async {
    final (:db, :raw) = open();
    final bad = db.addFeed(url: 'http://127.0.0.1:1/nope', title: '坏源');
    final good = db.addFeed(url: feedUrl, title: '好源');
    raw.execute('UPDATE feeds SET last_fetched_at = 0');
    db.setSetting('refreshInterval', '60');
    db.setSetting('notifyUpdates', '0');

    final added = await BackgroundRefresh.run(db);
    expect(added, 2, reason: '好源照常入库');
    expect(db.feed(bad)!.lastError, isNotNull);
    expect(db.feed(good)!.lastError, isNull);
  });
}
