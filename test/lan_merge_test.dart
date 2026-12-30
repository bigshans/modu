import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/lan_sync.dart';
import 'package:modu/services/opml.dart';
import 'package:sqlite3/sqlite3.dart';
import 'dart:convert';
import 'dart:io';

/// 局域网同步：OPML 合并规则 + 「递清单 / 收下选中」的联动
void main() {
  int now(int delta) => DateTime.now().millisecondsSinceEpoch + delta;

  group('OPML 合并', () {
    OpmlEntry entry(String url, {String title = 'T', String? folder, int? at}) =>
        OpmlEntry(title: title, xmlUrl: url, folder: folder, updatedAt: at);

    test('导出带上 updatedAt，能原样读回来', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      final id = db.addFeed(url: 'https://a.com/feed', title: 'A', folder: '科技');
      db.updateFeed(id, url: 'https://a.com/feed', title: 'A 改名');
      final stamp = db.feed(id)!.updatedAt;

      final xml = exportOpml(db.feeds());
      final back = parseOpml(xml);
      expect(back.entries.single.updatedAt, stamp);
      expect(back.entries.single.xmlUrl, 'https://a.com/feed');
    });

    test('新订阅直接加，已存在的默认跳过', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      db.addFeed(url: 'https://a.com/feed', title: 'A');

      final first = importOpmlEntries(db, [
        entry('https://a.com/feed', title: 'A', folder: '科技', at: now(-100000)),
        entry('https://b.com/feed', title: 'B'),
      ]);
      expect(first.added, 1);
      expect(first.skipped, 1);
      expect(db.feeds().firstWhere((f) => f.url == 'https://a.com/feed').folder, isNull);
    });

    test('merge 模式按修改时间取新的', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      final id = db.addFeed(url: 'https://a.com/feed', title: '本地标题', folder: '本地夹');
      final localAt = db.feed(id)!.updatedAt!;

      var r = importOpmlEntries(db, [
        entry('https://a.com/feed', title: '对方标题', folder: '对方夹', at: localAt - 1000),
      ], merge: true);
      expect(r.updated, 0);
      expect(db.feed(id)!.title, '本地标题');

      r = importOpmlEntries(db, [
        entry('https://a.com/feed', title: '对方标题', folder: '对方夹', at: localAt + 1000),
      ], merge: true);
      expect(r.updated, 1);
      expect(db.feed(id)!.title, '对方标题');
      expect(db.feed(id)!.folder, '对方夹');
    });

    test('对方没带 updatedAt（别的阅读器导出）不动已有条目', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      final id = db.addFeed(url: 'https://a.com/feed', title: '本地');
      final r = importOpmlEntries(db, [entry('https://a.com/feed', title: '别人')], merge: true);
      expect(r.updated, 0);
      expect(db.feed(id)!.title, '本地');
    });
  });

  group('递清单 / 收下选中', () {
    test('连上把自己的清单递给对方：对方只收到清单，不写库', () async {
      final dbA = Db.forTesting(sqlite3.openInMemory());
      dbA.addFeed(url: 'https://a1.com/feed', title: 'A1');
      final dbB = Db.forTesting(sqlite3.openInMemory());
      dbB.addFeed(url: 'https://b1.com/feed', title: 'B1');

      final offers = <LanOffer>[];
      final serverA = LanSyncServer(dbA, onOffer: offers.add);
      await serverA.start();
      addTearDown(serverA.stop);
      final urlA = 'http://127.0.0.1:${serverA.port}/${serverA.code}';

      await LanSyncClient.offer(urlA, dbB);

      expect(offers, hasLength(1));
      expect(offers.single.entries.map((e) => e.xmlUrl), ['https://b1.com/feed']);
      expect(offers.single.address, isNotEmpty);
      expect(dbA.feeds(), hasLength(1), reason: '收到清单不等于收下订阅');
    });

    test('收下选中：只把勾中的写进本机', () async {
      final dbA = Db.forTesting(sqlite3.openInMemory());
      dbA.addFeed(url: 'https://a1.com/feed', title: 'A1');
      dbA.addFeed(url: 'https://a2.com/feed', title: 'A2');
      final server = LanSyncServer(dbA);
      await server.start();
      addTearDown(server.stop);
      final url = 'http://127.0.0.1:${server.port}/${server.code}';

      final dbB = Db.forTesting(sqlite3.openInMemory());
      final entries = await LanSyncClient.fetchEntries(url);
      expect(entries, hasLength(2));
      expect(dbB.feeds(), isEmpty, reason: '看一眼不动本机库');

      final bundle = await LanSyncClient.fetchBundle(url);
      final picked = bundle.feeds.where((f) => f.url == 'https://a1.com/feed');
      final result = LanSyncClient.applySubscriptions(dbB, picked.toList());
      expect(result.added, 1);
      expect(dbB.feeds().map((f) => f.url), ['https://a1.com/feed']);
    });

    test('offer 端点要口令，GET 不行，非 OPML 不写库', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      final server = LanSyncServer(db);
      await server.start();
      addTearDown(server.stop);
      final client = HttpClient();
      addTearDown(client.close);

      final bad = Uri.parse('http://127.0.0.1:${server.port}/offer/wrong');
      var res = await (await client.postUrl(bad)).close();
      expect(res.statusCode, 403);
      await res.drain<void>();

      final good = Uri.parse('http://127.0.0.1:${server.port}/offer/${server.code}');
      res = await (await client.getUrl(good)).close();
      expect(res.statusCode, 405);
      await res.drain<void>();

      final req = await client.postUrl(good);
      req.write('not opml');
      res = await req.close();
      expect(res.statusCode, 400);
      await res.drain<void>();
      expect(db.feeds(), isEmpty);
    });

    test('sync 一步到位：拉全量 + 递过去 + 全部收下', () async {
      final dbA = Db.forTesting(sqlite3.openInMemory());
      dbA.addFeed(url: 'https://a1.com/feed', title: 'A1');
      final offers = <int>[];
      final serverA = LanSyncServer(dbA, onOffer: (o) => offers.add(o.entries.length));
      await serverA.start();
      addTearDown(serverA.stop);
      final urlA = 'http://127.0.0.1:${serverA.port}/${serverA.code}';

      final dbB = Db.forTesting(sqlite3.openInMemory());
      dbB.addFeed(url: 'https://b1.com/feed', title: 'B1');

      final result = await LanSyncClient.sync(urlA, dbB);
      expect(result.feeds.added, 1);
      expect(dbB.feeds().map((f) => f.url), contains('https://a1.com/feed'));
      expect(offers, [1], reason: '对方也收到了 B 的清单');
      expect(dbA.feeds(), hasLength(1), reason: '对方那边要不要收由人家决定');
    });
  });

  test('关掉连接会通知对方：对方按来源地址移除', () async {
    final dbA = Db.forTesting(sqlite3.openInMemory());
    final removed = <String>[];
    final serverA = LanSyncServer(dbA, onDisconnect: removed.add);
    await serverA.start();
    addTearDown(serverA.stop);
    final urlA = 'http://127.0.0.1:${serverA.port}/${serverA.code}';

    await LanSyncClient.disconnect(urlA);
    expect(removed, ['127.0.0.1']);

    // 口令不对不触发
    await LanSyncClient.disconnect(
      'http://127.0.0.1:${serverA.port}/wrongtoken',
    ).catchError((_) {});
    expect(removed, hasLength(1));
  });

  test('测连通性：通的说耗时，不通也不炸', () async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.addFeed(url: 'https://a.com/feed', title: 'A');
    final server = LanSyncServer(db);
    await server.start();
    addTearDown(server.stop);
    final url = 'http://127.0.0.1:${server.port}/${server.code}';

    final ok = await LanSyncClient.ping(url);
    expect(ok.ok, isTrue);
    expect(ok.ms, greaterThanOrEqualTo(0));

    // /ping 是轻量端点，不导清单
    final client = HttpClient();
    final res = await (await client.getUrl(LanSyncClient.pingUrl(Uri.parse(url)))).close();
    expect(res.statusCode, 200);
    final body = await res.transform(utf8.decoder).join();
    expect(body, contains('ok'));
    client.close();

    final dead = await LanSyncClient.ping('http://127.0.0.1:1/xxx');
    expect(dead.ok, isFalse);

    final bad = await LanSyncClient.ping('不是地址');
    expect(bad.ok, isFalse);
  });
}
