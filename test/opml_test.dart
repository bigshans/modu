import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/models.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/opml.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('OPML 导入', () {
    test('扁平结构 + 文件夹', () {
      const raw = '''<?xml version="1.0" encoding="UTF-8"?>
<opml version="2.0">
  <head><title>我的订阅</title></head>
  <body>
    <outline text="科技">
      <outline type="rss" text="少数派" title="少数派" xmlUrl="https://sspai.com/feed" htmlUrl="https://sspai.com"/>
      <outline type="rss" text="Rust Blog" xmlUrl="https://blog.rust-lang.org/feed.xml"/>
    </outline>
    <outline type="rss" text="阮一峰" xmlUrl="https://www.ruanyifeng.com/blog/atom.xml"/>
  </body>
</opml>''';
      final doc = parseOpml(raw);
      expect(doc.title, '我的订阅');
      expect(doc.entries, hasLength(3));
      expect(doc.entries.first.folder, '科技');
      expect(doc.entries.first.siteUrl, 'https://sspai.com');
      expect(doc.entries.last.folder, isNull, reason: '直接挂在 body 下的没有文件夹');
      expect(doc.entries.last.title, '阮一峰');
    });

    test('嵌套文件夹会拼成路径', () {
      const raw = '''<opml><body>
        <outline text="技术">
          <outline text="前端">
            <outline text="某博客" xmlUrl="https://a.example.com/feed"/>
          </outline>
        </outline>
      </body></opml>''';
      final doc = parseOpml(raw);
      expect(doc.entries.single.folder, '技术 / 前端');
    });

    test('同一个源重复出现只保留一条', () {
      const raw = '''<opml><body>
        <outline text="A" xmlUrl="https://dup.example.com/feed"/>
        <outline text="B" xmlUrl="https://dup.example.com/feed"/>
      </body></opml>''';
      expect(parseOpml(raw).entries, hasLength(1));
    });

    test('没有 xmlUrl 的 outline 不算订阅', () {
      const raw = '''<opml><body><outline text="只有文件夹"/></body></opml>''';
      expect(parseOpml(raw).entries, isEmpty);
    });

    test('不是 OPML 会明确报错', () {
      expect(() => parseOpml('<rss><channel/></rss>'), throwsA(isA<OpmlFormatException>()));
      expect(() => parseOpml('hello'), throwsA(isA<OpmlFormatException>()));
    });
  });

  group('真实导出文件的兼容性', () {
    test('Thunderbird 导出的 OPML（带 fz: 命名空间、嵌套 outline）', () {
      final raw = File('test/fixtures/thunderbird.opml').readAsStringSync();
      final doc = parseOpml(raw);
      expect(doc.title, contains('Thunderbird'));
      expect(doc.entries, hasLength(2));
      expect(doc.entries.first.title, 'The Vue Point');
      expect(doc.entries.first.xmlUrl, 'https://blog.vuejs.org/feed.rss');
      expect(doc.entries.first.folder, 'The Vue Point');
    });

    test('带 UTF-8 BOM 的文件也能解析', () {
      final raw = File('test/fixtures/thunderbird.opml').readAsBytesSync();
      final withBom = [0xEF, 0xBB, 0xBF, ...raw];
      expect(parseOpml(decodeOpmlBytes(withBom)).entries, hasLength(2));
    });

    test('非 UTF-8 的字节不会直接炸', () {
      final bytes = latin1.encode('<opml><body><outline text="café" xmlUrl="https://x.com/f"/></body></opml>');
      final doc = parseOpml(decodeOpmlBytes(bytes));
      expect(doc.entries.single.title, 'café');
    });
  });

  group('写入数据库', () {
    test('已存在的源跳过，其余按文件夹归类', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      db.addFeed(url: 'https://sspai.com/feed', title: '旧名字', folder: '旧文件夹');

      const raw = '''<opml><body>
        <outline text="科技">
          <outline text="少数派" xmlUrl="https://sspai.com/feed"/>
          <outline text="Rust Blog" xmlUrl="https://blog.rust-lang.org/feed.xml"/>
        </outline>
        <outline text="阮一峰" xmlUrl="https://www.ruanyifeng.com/blog/atom.xml"/>
      </body></opml>''';
      final result = importOpmlEntries(db, parseOpml(raw).entries);

      expect(result.added, 2);
      expect(result.skipped, 1, reason: '少数派已经在库里了');

      final feeds = db.feeds();
      expect(feeds, hasLength(3));
      final rust = feeds.firstWhere((f) => f.title == 'Rust Blog');
      expect(rust.folder, '科技');
      final ryyf = feeds.firstWhere((f) => f.title == '阮一峰');
      expect(ryyf.folder, isNull);
      // 已有的那条不能被覆盖
      final sspai = feeds.firstWhere((f) => f.url == 'https://sspai.com/feed');
      expect(sspai.title, '旧名字');
      db.close();
    });
  });

  group('OPML 导出', () {
    Feed feed(int id, String title, String url, String? folder) => Feed(
      id: id,
      url: url,
      title: title,
      addedAt: 0,
      folder: folder,
    );

    test('导出的结构能被自己解析回来（往返一致）', () {
      final feeds = [
        feed(1, '少数派', 'https://sspai.com/feed', '科技'),
        feed(2, 'Rust Blog', 'https://blog.rust-lang.org/feed.xml', '科技'),
        feed(3, '阮一峰', 'https://www.ruanyifeng.com/blog/atom.xml', null),
      ];
      final xml = exportOpml(feeds);
      expect(xml, contains('<opml version="2.0"'));
      expect(xml, contains('xmlns:modu='), reason: '带自己的命名空间存修改时间');

      final back = parseOpml(xml);
      expect(back.entries, hasLength(3));
      final sspai = back.entries.firstWhere((e) => e.title == '少数派');
      expect(sspai.folder, '科技');
      expect(sspai.xmlUrl, 'https://sspai.com/feed');
      final ryyf = back.entries.firstWhere((e) => e.title == '阮一峰');
      expect(ryyf.folder, isNull);
    });

    test('标题里的特殊字符会被转义', () {
      final xml = exportOpml([feed(1, 'A & B <test>', 'https://x.com/feed?a=1&b=2', null)]);
      expect(xml, contains('A &amp; B &lt;test&gt;'));
      expect(xml, contains('a=1&amp;b=2'));
      final back = parseOpml(xml);
      expect(back.entries.single.title, 'A & B <test>');
      expect(back.entries.single.xmlUrl, 'https://x.com/feed?a=1&b=2');
    });
  });
}
