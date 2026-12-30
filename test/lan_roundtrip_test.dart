import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/lan_sync.dart';
import 'package:modu/services/opml.dart';
import 'package:sqlite3/sqlite3.dart';

/// A 机（有订阅）→ 局域网 → B 机（空库）完整走一遍
void main() {
  test('A 分享 / B 导入：文件夹和条目都对得上', () async {
    // A 机
    final dbA = Db.forTesting(sqlite3.openInMemory());
    dbA.addFeed(url: 'https://sspai.com/feed', title: '少数派', folder: '科技');
    dbA.addFeed(url: 'https://blog.rust-lang.org/feed.xml', title: 'Rust Blog', folder: '科技');
    dbA.addFeed(url: 'https://www.ruanyifeng.com/blog/atom.xml', title: '阮一峰');

    final server = LanSyncServer(dbA);
    final url = await server.start();
    // ignore: avoid_print
    print('分享地址: $url');

    final client = HttpClient();
    final res = await (await client.getUrl(Uri.parse(url))).close();
    expect(res.statusCode, 200);
    expect(res.headers.contentType?.mimeType, contains('opml'));
    final body = await res.transform(utf8.decoder).join();

    // B 机
    final dbB = Db.forTesting(sqlite3.openInMemory());
    final result = importOpmlEntries(dbB, parseOpml(body).entries);
    // ignore: avoid_print
    print('B 导入结果: added=${result.added} skipped=${result.skipped}');

    expect(result.added, 3);
    final feeds = dbB.feeds();
    expect(feeds.map((f) => f.title), containsAll(['少数派', 'Rust Blog', '阮一峰']));
    expect(feeds.firstWhere((f) => f.title == '少数派').folder, '科技');
    expect(feeds.firstWhere((f) => f.title == '阮一峰').folder, isNull);

    // 再导一次：应该全部跳过
    final again = importOpmlEntries(dbB, parseOpml(body).entries);
    expect(again.added, 0);
    expect(again.skipped, 3);

    await server.stop();
    client.close();
    dbA.close();
    dbB.close();
  });
}
