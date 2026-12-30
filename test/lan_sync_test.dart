import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/lan_sync.dart';
import 'package:modu/services/net.dart';
import 'package:modu/services/opml.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('粘贴地址补全协议，口令不能丢', () {
    expect(LanSyncServer.normalizeUrl('192.168.1.5:8080/abc123'),
        'http://192.168.1.5:8080/abc123');
    expect(LanSyncServer.normalizeUrl('http://192.168.1.5:8080/abc123'),
        'http://192.168.1.5:8080/abc123');
    expect(LanSyncServer.normalizeUrl('  http://x/y  '), 'http://x/y');
  });

  test('分享端：带口令能拉到 OPML，口令不对返回 403', () async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.addFeed(url: 'https://a.com/feed', title: 'A', folder: '科技');
    db.addFeed(url: 'https://b.com/feed', title: 'B');

    final server = LanSyncServer(db);
    final url = await server.start();
    expect(url, contains('http://'));
    expect(server.isRunning, isTrue);

    final client = HttpClient();
    // 正确地址
    var res = await (await client.getUrl(Uri.parse(url))).close();
    expect(res.statusCode, 200);
    final body = await res.transform(utf8.decoder).join();
    final doc = parseOpml(body);
    expect(doc.entries, hasLength(2));
    expect(doc.entries.first.folder, '科技');

    // 错误口令
    final badUrl = url.replaceFirst(RegExp(r'/[^/]+$'), '/wrongtoken');
    res = await (await client.getUrl(Uri.parse(badUrl))).close();
    expect(res.statusCode, 403);

    await server.stop();
    expect(server.isRunning, isFalse);
    client.close();
    db.close();
  });

  test('局域网请求绕过全局代理：配了代理也能直连', () async {
    final dbA = Db.forTesting(sqlite3.openInMemory());
    dbA.addFeed(url: 'https://a.com/feed', title: 'A');
    final dbB = Db.forTesting(sqlite3.openInMemory());
    dbB.addFeed(url: 'https://b.com/feed', title: 'B');

    final offers = <LanOffer>[];
    final removed = <String>[];
    final server = LanSyncServer(dbA, onOffer: offers.add, onDisconnect: removed.add);
    await server.start();
    addTearDown(server.stop);
    final url = 'http://127.0.0.1:${server.port}/${server.code}';

    // 模拟 main() 里的全局代理接管，并把代理指向一个不存在的端口
    final prev = HttpOverrides.current;
    HttpOverrides.global = NetHttpOverrides();
    Net.setProxy('127.0.0.1:1');
    addTearDown(() {
      Net.setProxy(null);
      HttpOverrides.global = prev;
    });

    final bundle = await LanSyncClient.fetchBundle(url);
    expect(bundle.feeds.single.entry.xmlUrl, 'https://a.com/feed');
    await LanSyncClient.offer(url, dbB);
    expect(offers, hasLength(1));
    expect((await LanSyncClient.ping(url)).ok, isTrue);
    await LanSyncClient.disconnect(url);
    expect(removed, ['127.0.0.1']);
  });

  test('挑局域网地址：优先真实网卡，跳过 docker / VPN / 蜂窝', () {
    expect(
      LanSyncServer.pickLanIp([
        (name: 'docker0', addresses: ['172.17.0.1']),
        (name: 'wlan0', addresses: ['192.168.1.23']),
      ]),
      '192.168.1.23',
    );
    expect(
      LanSyncServer.pickLanIp([
        (name: 'rmnet_data0', addresses: ['10.20.30.40']),
        (name: 'wlan0', addresses: ['192.168.1.23']),
      ]),
      '192.168.1.23',
    );
    expect(
      LanSyncServer.pickLanIp([
        (name: 'Meta', addresses: ['198.18.0.1']),
        (name: 'enp3s0', addresses: ['192.168.0.8']),
      ]),
      '192.168.0.8',
    );
    expect(
      LanSyncServer.pickLanIp([
        (name: 'vEthernet (WSL)', addresses: ['192.168.56.1']),
        (name: 'WLAN', addresses: ['192.168.1.23']),
      ]),
      '192.168.1.23',
    );
    expect(LanSyncServer.pickLanIp(const []), isNull);
  });
}
