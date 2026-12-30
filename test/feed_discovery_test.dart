import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/feed_service.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('YouTube 频道地址能换成订阅地址', () {
    expect(
      FeedService.platformFeedUrls('https://www.youtube.com/channel/UCabc123def456ghi789jkl'),
      ['https://www.youtube.com/feeds/videos.xml?channel_id=UCabc123def456ghi789jkl'],
    );
  });

  test('YouTube @handle /c/ 这类地址从页面里抠频道 ID', () {
    const html = '<script>var x = {"channelId":"UCq-Fj5jknLsUf-MWSy4_brA","y":1}</script>';
    expect(
      FeedService.platformFeedUrls('https://www.youtube.com/@someone', html: html),
      ['https://www.youtube.com/feeds/videos.xml?channel_id=UCq-Fj5jknLsUf-MWSy4_brA'],
    );
    expect(
      FeedService.platformFeedUrls('https://www.youtube.com/@someone', html: '<html></html>'),
      isEmpty,
    );
  });

  test('Substack / Medium / Blogger 的固定地址', () {
    expect(
      FeedService.platformFeedUrls('https://someone.substack.com/p/some-post'),
      ['https://someone.substack.com/feed'],
    );
    expect(
      FeedService.platformFeedUrls('https://medium.com/@writer'),
      ['https://medium.com/feed/@writer'],
    );
    expect(
      FeedService.platformFeedUrls('https://mypage.blogspot.com/2024/01/x.html'),
      ['https://mypage.blogspot.com/feeds/posts/default?alt=rss'],
    );
  });


  test('discoverFeedLinks 保留 link title，并区分页面声明和常见地址', () {
    const html = '''
<html><head>
<link rel="alternate" type="application/rss+xml" title="文章" href="/feed.xml" />
<link rel="alternate" type="application/atom+xml" title="评论" href="/comments/feed/" />
<link rel="alternate" type="application/feed+json" title="JSON" href="/feed.json" />
<link rel="alternate stylesheet" type="text/css" href="/style.css" />
</head><body></body></html>''';
    final links = FeedService.discoverFeedLinks(html, 'https://example.com/blog/post');
    final declared = links.where((f) => f.source == '页面声明').toList();
    expect(declared, hasLength(2));
    expect(declared[0].label, '文章');
    expect(declared[0].url, 'https://example.com/feed.xml');
    expect(declared[1].label, '评论');
    expect(declared[1].url, 'https://example.com/comments/feed/');
    final guessed = links.where((f) => f.source == '常见地址').toList();
    expect(guessed.any((f) => f.url == 'https://example.com/feed'), isTrue);
    expect(links.map((f) => f.url).toSet().length, links.length);
  });

  test('添加网页地址不会自动探测订阅源，只提示手动点「查找订阅源」', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    server.listen((req) {
      requests++;
      req.response.headers.contentType = ContentType.html;
      req.response.write('''
<html><head>
<link rel="alternate" type="application/rss+xml" title="文章" href="/feed.xml" />
<link rel="alternate" type="application/rss+xml" title="评论" href="/comments.xml" />
</head><body>hi</body></html>''');
      req.response.close();
    });
    final db = Db.forTesting(sqlite3.openInMemory());
    try {
      final service = FeedService(db);
      await expectLater(
        service.add('http://127.0.0.1:${server.port}/'),
        throwsA(isA<FeedFormatException>().having(
          (e) => e.message,
          'message',
          contains('查找订阅源'),
        )),
      );
      expect(requests, 1, reason: '只请求用户给的页面，不能自动去试 /feed.xml 等候选');
    } finally {
      await server.close(force: true);
      db.close();
    }
  });

  test('previewFeed 只读订阅信息，给 AI 建议用', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      req.response.headers.contentType =
          ContentType('application', 'rss+xml', charset: 'utf-8');
      req.response.add(utf8.encode('''<?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel>
<title>示例科技源</title><link>https://example.com</link>
<item><title>第一篇科技文章</title></item><item><title>第二篇科技文章</title></item>
</channel></rss>'''));
      req.response.close();
    });
    final db = Db.forTesting(sqlite3.openInMemory());
    try {
      final info = await FeedService(db).previewFeed('http://127.0.0.1:${server.port}/feed.xml');
      expect(info.title, '示例科技源');
      expect(info.siteUrl, 'https://example.com');
      expect(info.articleTitles, contains('第一篇科技文章'));
      expect(db.feeds(), isEmpty, reason: '预览不写库');
    } finally {
      await server.close(force: true);
      db.close();
    }
  });

  test('普通站点没有平台规则，交给页面声明和常见路径', () {
    expect(FeedService.platformFeedUrls('https://example.com/post/1'), isEmpty);
    expect(FeedService.platformFeedUrls('not a url'), isEmpty);
  });
}
