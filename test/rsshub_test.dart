import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/feed_service.dart';
import 'package:modu/data/models.dart';
import 'package:modu/services/rsshub.dart';
import 'package:modu/services/rsshub_rules.dart';
import 'package:modu/state/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  const instances = [
    'https://rsshub.app',
    'https://mirror.example.com',
  ];

  group('实例解析', () {
    test('补协议、去结尾斜杠、去重，坏的单独列出来', () {
      final r = RssHub.parseInstances(
        'rsshub.app/\n'
        'https://mirror.example.com//\n'
        '  # 注释行\n'
        'http://127.0.0.1:1200/rsshub/\n'
        'rsshub.app\n'
        'ftp://x.com\n'
        'not a url',
      );
      expect(r.instances, [
        'https://rsshub.app',
        'https://mirror.example.com',
        'http://127.0.0.1:1200/rsshub',
      ]);
      expect(r.invalid, ['ftp://x.com', 'not a url']);
    });

    test('默认实例官方排第一', () {
      expect(RssHub.defaultInstances.first, RssHub.official);
    });
  });

  group('认路由', () {
    test('rsshub:// 与裸路径', () {
      expect(RssHub.parse('rsshub://twitter/user/xxx', instances)?.route,
          '/twitter/user/xxx');
      expect(RssHub.parse('/github/issue/DIYgod/RSSHub/', instances)?.route,
          '/github/issue/DIYgod/RSSHub');
      expect(RssHub.parse('github/issue/a/b', instances)?.route, '/github/issue/a/b');
      expect(RssHub.parse('bilibili/user/video/123?limit=10', instances)?.route,
          '/bilibili/user/video/123?limit=10');
    });

    test('实例下的完整地址：认得出来是哪个实例', () {
      final r = RssHub.parse('https://mirror.example.com/twitter/user/xxx', instances);
      expect(r?.route, '/twitter/user/xxx');
      expect(r?.base, 'https://mirror.example.com');
    });

    test('挂着子路径的实例，路由里不带子路径', () {
      final r = RssHub.parse(
        'https://self.host/rsshub/twitter/user/xxx',
        ['https://self.host/rsshub'],
      );
      expect(r?.route, '/twitter/user/xxx');
      expect(r?.base, 'https://self.host/rsshub');
    });

    test('普通订阅地址不会被当成路由', () {
      expect(RssHub.parse('https://example.com/feed.xml', instances), isNull);
      expect(RssHub.parse('https://rsshub.app.example.com/x/y', instances), isNull);
      expect(RssHub.parse('example.com/feed', instances), isNull);
    });

    test('拼回去是原样', () {
      final route = RssHub.parse('rsshub://twitter/user/xxx', instances)!.route;
      final url = RssHub.join('https://rsshub.app/', route);
      expect(url, 'https://rsshub.app/twitter/user/xxx');
      expect(RssHub.routeOfFeedUrl(url, 'https://rsshub.app'), route);
    });
  });

  group('换实例', () {
    late Db db;
    late int feedId;

    setUp(() {
      db = Db.forTesting(sqlite3.openInMemory());
      feedId = db.addFeed(
        url: 'https://rsshub.app/twitter/user/xxx',
        title: '推特',
        rsshubBase: 'https://rsshub.app',
      );
      db.insertArticles(feedId, [
        ParsedItem(guid: 'a', title: 'A', url: 'https://rsshub.app/twitter/user/xxx/1'),
        ParsedItem(guid: 'b', title: 'B', url: 'https://example.com/original'),
      ], now: () => 0);
    });

    test('路由不动，base 和文章链接一起换', () {
      final moved = db.repointRssHubInstances('https://mirror.example.com');
      expect(moved, 1);

      final feed = db.feed(feedId)!;
      expect(feed.rsshubBase, 'https://mirror.example.com');
      expect(feed.url, 'https://mirror.example.com/twitter/user/xxx');

      final urls = db.articles().map((a) => a.url).toList();
      // 指着旧实例的链接跟着换；原站链接一根手指都不碰
      expect(urls, contains('https://mirror.example.com/twitter/user/xxx/1'));
      expect(urls, contains('https://example.com/original'));
    });

    test('普通订阅不动，编辑里不传 rsshubBase 也不会丢', () {
      final plain = db.addFeed(url: 'https://a.com/feed', title: 'A');
      db.updateFeed(plain, url: 'https://a.com/feed', title: 'A2');
      expect(db.feed(plain)!.rsshubBase, isNull);

      db.updateFeed(feedId, url: 'https://rsshub.app/twitter/user/xxx', title: '推特');
      expect(db.feed(feedId)!.rsshubBase, 'https://rsshub.app');
    });

    test('升级前订的老地址会被认领成 RSSHub 订阅', () {
      final old = db.addFeed(url: 'https://rsshub.app/github/issue/a/b', title: '老订阅');
      final plain = db.addFeed(url: 'https://example.com/feed', title: '普通');
      expect(db.adoptRssHubInstances(['https://rsshub.app']), 1);
      expect(db.feed(old)!.rsshubBase, 'https://rsshub.app');
      expect(db.feed(plain)!.rsshubBase, isNull);
    });

    test('换成同一个实例是空操作', () {
      expect(db.repointRssHubInstances('https://rsshub.app/'), 0);
    });
  });

  group('加订阅', () {
    const xml = '<?xml version="1.0"?><rss version="2.0"><channel>'
        '<title>推特</title><link>https://twitter.com/xxx</link>'
        '<item><guid>1</guid><title>第一条</title>'
        '<description>正文正文正文正文正文正文正文正文正文</description></item>'
        '</channel></rss>';

    test('添加不等网络：先把订阅建出来，刷新再补内容', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      final hits = <String>[];
      server.listen((req) {
        hits.add(req.uri.toString());
        req.response.write(xml);
        req.response.close();
      });
      addTearDown(server.close);
      final base = 'http://127.0.0.1:${server.port}';

      final db = Db.forTesting(sqlite3.openInMemory());
      final service = FeedService(
        db,
        rsshubInstances: ['http://127.0.0.1:1', base],
        // 只用在用的这个，不会去挨个试
        rsshubInstance: base,
      );
      final feed = await service.add('rsshub://twitter/user/xxx');

      expect(feed.url, '$base/twitter/user/xxx');
      expect(feed.rsshubBase, base);
      // 添加阶段一个请求都不发
      expect(hits, isEmpty);
      expect(db.articles(), isEmpty);

      await service.refresh(feed);
      expect(hits.single, '/twitter/user/xxx');
      expect(db.articles().length, 1);
      expect(db.feed(feed.id)!.title, '推特');
    });

    test('添加订阅时可带上单独设置，RSSHub 也能选实例', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      final service = FeedService(
        db,
        rsshubInstances: ['http://127.0.0.1:1', 'http://127.0.0.1:2'],
        rsshubInstance: 'http://127.0.0.1:1',
      );
      final feed = await service.add(
        'rsshub://twitter/user/xxx',
        options: const FeedOptions(
          rsshubBase: 'http://127.0.0.1:2',
          proxyMode: 'direct',
          fetchPolicy: 'never',
          refreshInterval: 15,
          translateLang: 'ja',
          translateMode: 'bilingual',
        ),
      );
      expect(feed.url, 'http://127.0.0.1:2/twitter/user/xxx');
      expect(feed.rsshubBase, 'http://127.0.0.1:2');
      expect(feed.proxyMode, 'direct');
      expect(feed.fetchPolicy, 'never');
      expect(feed.refreshInterval, 15);
      expect(feed.translateLang, 'ja');
      expect(feed.translateMode, 'bilingual');
      db.close();
    });

    test('普通订阅同样带设置入库', () async {
      const xml = '<?xml version="1.0"?><rss version="2.0"><channel>'
          '<title>普通源</title><link>https://example.com</link>'
          '<item><guid>1</guid><title>第一条</title>'
          '<description>正文正文正文正文正文正文正文正文正文</description></item>'
          '</channel></rss>';
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) {
        req.response.write(xml);
        req.response.close();
      });
      addTearDown(server.close);
      final db = Db.forTesting(sqlite3.openInMemory());
      final feed = await FeedService(db).add(
        'http://127.0.0.1:${server.port}/feed.xml',
        options: const FeedOptions(
          proxyMode: 'proxy',
          fetchPolicy: 'always',
          refreshInterval: 30,
          translateLang: 'en',
          translateMode: 'translated',
        ),
      );
      final saved = db.feed(feed.id)!;
      expect(saved.proxyMode, 'proxy');
      expect(saved.fetchPolicy, 'always');
      expect(saved.refreshInterval, 30);
      expect(saved.translateLang, 'en');
      expect(saved.translateMode, 'translated');
      db.close();
    });

    test('同一个路由不重复订阅', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) {
        req.response.write(xml);
        req.response.close();
      });
      addTearDown(server.close);
      final base = 'http://127.0.0.1:${server.port}';
      final db = Db.forTesting(sqlite3.openInMemory());
      final service = FeedService(db, rsshubInstances: [base]);

      final a = await service.add('rsshub://twitter/user/xxx');
      // 换成完整地址再订一次，还是同一条
      final b = await service.add('$base/twitter/user/xxx');
      expect(b.id, a.id);
      expect(db.feeds().length, 1);
    });

    test('实例 503 也照样先把订阅加上，刷新时记下错误', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) {
        req.response.statusCode = 503;
        req.response.write('Service Unavailable');
        req.response.close();
      });
      addTearDown(server.close);
      final base = 'http://127.0.0.1:${server.port}';
      final db = Db.forTesting(sqlite3.openInMemory());
      final service = FeedService(db, rsshubInstances: [base]);

      final feed = await service.add('rsshub://bilibili/user/dynamic/123');

      expect(feed.url, '$base/bilibili/user/dynamic/123');
      expect(feed.rsshubBase, base);
      // 添加不发请求：标题先用路由凑，错误等刷新时才记
      expect(feed.title, 'dynamic 123');
      expect(feed.lastError, isNull);
      expect(db.articles(), isEmpty);

      await expectLater(service.refresh(feed), throwsA(anything));
      expect(db.feed(feed.id)!.lastError, isNotNull);
      expect(db.articles(), isEmpty);
    });

    test('刷新只打选中的实例，不挨个试别的', () async {
      final bad = await HttpServer.bind('127.0.0.1', 0);
      var hits = 0;
      bad.listen((req) {
        hits++;
        req.response.statusCode = 403;
        req.response.write('nope');
        req.response.close();
      });
      addTearDown(bad.close);
      final good = await HttpServer.bind('127.0.0.1', 0);
      good.listen((req) {
        req.response.write(xml);
        req.response.close();
      });
      addTearDown(good.close);

      final badBase = 'http://127.0.0.1:${bad.port}';
      final goodBase = 'http://127.0.0.1:${good.port}';
      final db = Db.forTesting(sqlite3.openInMemory());
      final service = FeedService(
        db,
        rsshubInstances: [badBase, goodBase],
        rsshubInstance: badBase,
      );

      final feed = await service.add('rsshub://twitter/user/xxx');
      expect(feed.url, '$badBase/twitter/user/xxx');
      expect(feed.rsshubBase, badBase);
      expect(hits, 0);

      await expectLater(service.refresh(feed), throwsA(anything));

      // 只打了选中的那个实例一下，没有跑去挨个试别的实例
      expect(hits, 1);
      expect(db.feed(feed.id)!.lastError, isNotNull);
      expect(db.articles(), isEmpty);
    });

    test('实例不响应：添加立刻返回，刷新到点就报错', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      // 故意不响应：模拟挂死的实例
      server.listen((req) {});
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';
      final db = Db.forTesting(sqlite3.openInMemory());
      final service = FeedService(
        db,
        rsshubInstances: [base],
        rssHubTimeout: const Duration(milliseconds: 300),
      );

      final addWatch = Stopwatch()..start();
      final feed = await service.add('rsshub://twitter/user/xxx');
      addWatch.stop();

      expect(feed.url, '$base/twitter/user/xxx');
      expect(feed.lastError, isNull);
      // 添加根本不碰网络
      expect(addWatch.elapsed, lessThan(const Duration(seconds: 1)));

      final refreshWatch = Stopwatch()..start();
      await expectLater(service.refresh(feed), throwsA(anything));
      refreshWatch.stop();
      expect(refreshWatch.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('一个实例都没配时给出能看懂的话', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      final service = FeedService(db);
      expect(
        () => service.add('rsshub://twitter/user/xxx'),
        throwsA(predicate((e) => '$e'.contains('RSSHub'))),
      );
    });
  });

  group('官方文档解析', () {
    const html = '<h2 id="x-official">Official</h2>'
        '<table><thead><tr><th>URL</th><th>Location</th></tr></thead><tbody>'
        '<tr><td><a target="_blank" href="https://rsshub.app">rsshub.app</a></td>'
        '<td>🇺🇸</td><td><a href="https://github.com/DIYgod">DIYgod</a></td></tr>'
        '</tbody></table>'
        '<h2 id="x-public">Public</h2>'
        '<table><tbody>'
        '<tr><td><a href="https://rsshub.rssforever.com">rsshub.rssforever.com</a></td>'
        '<td>🇦🇪</td><td><a href="https://www.ioiox.com">Stille</a></td></tr>'
        '<tr><td><a href="https://hub.slarker.me/">hub.slarker.me</a></td>'
        '<td>🇺🇸</td><td>Slarker</td></tr>'
        '</tbody></table>';

    test('只抓第一列的实例地址，维护者主页不算', () {
      expect(RssHub.parseInstancesDoc(html), [
        'https://rsshub.app',
        'https://rsshub.rssforever.com',
        'https://hub.slarker.me',
      ]);
    });

    test('官方不在第一行也挪到最前面', () {
      const reversed = '<table><tbody>'
          '<tr><td><a href="https://hub.slarker.me">hub.slarker.me</a></td></tr>'
          '<tr><td><a href="https://rsshub.app">rsshub.app</a></td></tr>'
          '</tbody></table>';
      expect(RssHub.parseInstancesDoc(reversed).first, RssHub.official);
    });

    test('没有表格就返回空，交给上层退回内置列表', () {
      expect(RssHub.parseInstancesDoc('<html>改版了</html>'), isEmpty);
    });
  });

  group('设置里的实例列表', () {
    ProviderContainer containerFor(
      Db db, {
      Future<({List<String> instances, String? error})> Function()? fetch,
    }) {
      final container = ProviderContainer(overrides: [
        dbProvider.overrideWithValue(db),
        // 单测不联网：关掉「后台跟官方对一次」
        rssHubAutoRefreshProvider.overrideWithValue(false),
        if (fetch != null) rssHubOfficialFetcherProvider.overrideWithValue(fetch),
      ]);
      addTearDown(container.dispose);
      return container;
    }

    test('没填过就用内置默认值，默认选中第一个', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      final config = containerFor(db).read(rssHubConfigProvider);
      expect(config.instances, RssHub.defaultInstances);
      expect(config.active, RssHub.defaultInstances.first);
    });

    test('换成另一个实例：订阅地址整体挪过去', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      final id = db.addFeed(
        url: 'https://rsshub.app/twitter/user/xxx',
        title: '推特',
        rsshubBase: 'https://rsshub.app',
      );
      final container = containerFor(db);

      final moved = container.read(rssHubConfigProvider.notifier).select('https://mine.example.com');
      expect(moved, 1);
      expect(db.feed(id)!.url, 'https://mine.example.com/twitter/user/xxx');
      expect(db.feed(id)!.rsshubBase, 'https://mine.example.com');
      expect(container.read(rssHubConfigProvider).active, 'https://mine.example.com');
    });

    test('加实例：加进候选清单并直接选用', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      final container = containerFor(db);
      final r = container.read(rssHubConfigProvider.notifier).add('https://mine.example.com/');

      expect(r.invalid, isEmpty);
      final config = container.read(rssHubConfigProvider);
      expect(config.mine, ['https://mine.example.com']);
      expect(config.instances, contains('https://mine.example.com'));
      expect(config.active, 'https://mine.example.com');
    });

    test('刷新官方列表不会冲掉自己添加的实例', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      final container = containerFor(
        db,
        fetch: () async => (
          instances: ['https://rsshub.app', 'https://rss.official.example'],
          error: null,
        ),
      );
      final notifier = container.read(rssHubConfigProvider.notifier);
      notifier.add('https://mine.example.com');

      await notifier.refreshRemote();
      final config = container.read(rssHubConfigProvider);
      expect(config.mine, ['https://mine.example.com']);
      expect(config.remote, ['https://rsshub.app', 'https://rss.official.example']);
      expect(config.instances.first, 'https://mine.example.com');
      expect(config.active, 'https://mine.example.com');
    });

    test('把官方实例全移出后再加自己的，之前移出的不会被放回来', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      db.setSetting('rsshubInstances', 'https://a.example\nhttps://b.example');
      final container = containerFor(db);
      final notifier = container.read(rssHubConfigProvider.notifier);

      notifier.remove('https://a.example');
      notifier.remove('https://b.example');
      expect(container.read(rssHubConfigProvider).instances, isEmpty);

      notifier.add('https://own.example');
      final config = container.read(rssHubConfigProvider);
      expect(config.instances, ['https://own.example']);
      expect(config.hidden, ['https://a.example', 'https://b.example']);
    });

    test('删掉的官方实例刷新后不会再冒出来，恢复官方列表才放回', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      db.setSetting('rsshubInstances', 'https://rsshub.app\nhttps://rss.keep.example');
      Future<({List<String> instances, String? error})> fetcher() async => (
        instances: ['https://rsshub.app', 'https://rss.keep.example'],
        error: null,
      );
      final container = containerFor(db, fetch: fetcher);
      final notifier = container.read(rssHubConfigProvider.notifier);

      notifier.remove('https://rsshub.app');
      expect(container.read(rssHubConfigProvider).instances, ['https://rss.keep.example']);

      await notifier.refreshRemote();
      expect(container.read(rssHubConfigProvider).instances, ['https://rss.keep.example']);

      await notifier.reset();
      expect(
        container.read(rssHubConfigProvider).instances,
        ['https://rsshub.app', 'https://rss.keep.example'],
      );
    });

    test('老版本混在一起的列表升级时拆成自己加的 + 官方', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      db.setSetting('rsshubInstancesCustom', '1');
      db.setSetting('rsshubInstances', 'https://own.example\nhttps://rsshub.app');
      db.setSetting('rsshubInstance', 'https://own.example');
      final container = containerFor(
        db,
        fetch: () async => (
          instances: ['https://rsshub.app', 'https://rss.official.example'],
          error: null,
        ),
      );
      final config = container.read(rssHubConfigProvider);
      expect(config.mine, ['https://own.example']);
      expect(config.active, 'https://own.example');

      await container.read(rssHubConfigProvider.notifier).refreshRemote();
      final after = container.read(rssHubConfigProvider);
      expect(after.mine, ['https://own.example']);
      expect(after.instances, contains('https://rss.official.example'));
      expect(after.active, 'https://own.example');
    });

    test('删掉当前实例会切到列表里的下一个', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      db.setSetting('rsshubInstances', 'https://a.example\nhttps://b.example');
      db.setSetting('rsshubInstance', 'https://a.example');
      final id = db.addFeed(
        url: 'https://a.example/twitter/user/xxx',
        title: '推特',
        rsshubBase: 'https://a.example',
      );
      final container = containerFor(db);

      container.read(rssHubConfigProvider.notifier).remove('https://a.example');
      final config = container.read(rssHubConfigProvider);
      expect(config.instances, ['https://b.example']);
      expect(config.active, 'https://b.example');
      expect(db.feed(id)!.url, 'https://b.example/twitter/user/xxx');
    });

    test('地址写错不会被塞进列表', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      final container = containerFor(db);
      final r = container.read(rssHubConfigProvider.notifier).add('not a url');
      expect(r.invalid, isNotEmpty);
      expect(container.read(rssHubConfigProvider).instances, RssHub.defaultInstances);
    });
  });

  group('找路由 / 填参数', () {
    final rules = <String, dynamic>{
      'bilibili.com': {
        '_name': '哔哩哔哩',
        'space': [
          {
            'title': 'UP 主动态',
            'source': ['/:uid'],
            'target': '/bilibili/user/dynamic/:uid',
          },
          {
            'title': 'UP 主收藏夹',
            'source': ['/:uid/favlist'],
            'target': '/bilibili/user/fav/:uid',
          },
        ],
      },
      '78dm.net': {
        '_name': '78 动漫',
        'www': [
          {
            'title': '分类',
            'source': ['/*category', '/'],
            'target': '/78dm/:category?',
          },
        ],
      },
      'github.com': {
        '_name': 'GitHub',
        '.': [
          {
            'title': 'Repo Issues',
            'source': ['/:user/:repo/issues'],
            'target': '/github/issue/:user/:repo',
          },
        ],
      },
    };

    test('规则表展开成路由库并去重', () {
      final catalog = RssHubRules.catalogFromRules(rules);
      expect(catalog.map((e) => e.target), contains('/bilibili/user/dynamic/:uid'));
      expect(catalog.map((e) => e.target), contains('/78dm/:category?'));
      expect(catalog.map((e) => e.target), contains('/github/issue/:user/:repo'));
      final bili = catalog.firstWhere((e) => e.title == 'UP 主动态');
      expect(bili.label, '哔哩哔哩 · UP 主动态');
      expect(bili.params, {'uid': false});
    });

    test('关键词搜索：站点 + 标题 + 路由都能命中，多个词取交集', () {
      final catalog = RssHubRules.catalogFromRules(rules);
      expect(
        RssHubRules.searchCatalog(catalog, 'bilibili 动态').map((e) => e.title),
        ['UP 主动态'],
      );
      expect(
        RssHubRules.searchCatalog(catalog, 'github issue').map((e) => e.target),
        ['/github/issue/:user/:repo'],
      );
      expect(RssHubRules.searchCatalog(catalog, '不存在的站点'), isEmpty);
    });

    test('填参数：必填、可选、多参数', () {
      expect(
        RssHubRules.fillRoute('/bilibili/user/dynamic/:uid', {'uid': '123456'}),
        '/bilibili/user/dynamic/123456',
      );
      expect(
        RssHubRules.fillRoute('/bilibili/user/dynamic/:uid', {'uid': ''}),
        isNull,
      );
      expect(RssHubRules.fillRoute('/78dm/:category?', {'category': ''}), '/78dm');
      expect(
        RssHubRules.fillRoute('/78dm/:category?', {'category': 'robot'}),
        '/78dm/robot',
      );
      expect(
        RssHubRules.fillRoute(
          '/github/issue/:user/:repo',
          {'user': 'DIYgod', 'repo': 'RSSHub'},
        ),
        '/github/issue/DIYgod/RSSHub',
      );
    });
  });

  group('站点规则匹配', () {
    // 结构照抄 /api/radar/rules 精简后的样子
    final rules = <String, dynamic>{
      'bilibili.com': {
        '_name': '哔哩哔哩',
        'space': [
          {
            'title': 'UP 主动态',
            'source': ['/:uid'],
            'target': '/bilibili/user/dynamic/:uid',
          },
          {
            'title': 'UP 主收藏夹',
            'source': ['/:uid/favlist'],
            'target': '/bilibili/user/fav/:uid',
          },
          {
            'title': 'UP 主投稿',
            'source': ['/:uid'],
            'target': '/bilibili/user/video/:uid',
          },
        ],
      },
      '78dm.net': {
        '_name': '78 动漫',
        'www': [
          {
            'title': '分类',
            'source': ['/*category', '/'],
            'target': '/78dm/:category?',
          },
        ],
      },
      'github.com': {
        '_name': 'GitHub',
        '.': [
          {
            'title': 'Repo Issues',
            'source': ['/:user/:repo/issues'],
            'target': '/github/issue/:user/:repo',
          },
        ],
        'gist': [
          {
            'title': 'Gist Commits',
            'source': ['/:id'],
            'target': '/github/gist/:id',
          },
        ],
      },
      'root.example': {
        '_name': '首页站',
        'www': [
          {
            'title': '首页订阅',
            'source': ['/'],
            'target': '/root/feed',
          },
        ],
      },
      'example.com': {
        '_name': '',
        'www': [
          {
            'title': '关键词',
            'source': ['/search?q=:kw'],
            'target': '/example/keyword/:kw',
          },
        ],
      },
    };

    List<RssHubMatch> run(String url) =>
        RssHubRules.matchRules(rules, Uri.parse(url));

    test('子域名 + 路径参数', () {
      final m = run('https://space.bilibili.com/123456');
      expect(m.map((e) => e.route), [
        '/bilibili/user/dynamic/123456',
        '/bilibili/user/video/123456',
      ]);
      expect(m.first.label, '哔哩哔哩 · UP 主动态');
    });

    test('路径更长的那条规则命中，短的不重复凑数', () {
      // 和 Radar 一样：整条路径要么匹配、要么不匹配，不做「前缀也算」
      final m = run('https://space.bilibili.com/123456/favlist');
      expect(m.map((e) => e.route), ['/bilibili/user/fav/123456']);
    });

    test('通配符捕获整段路径，可选参数缺了就砍掉', () {
      expect(
        run('https://www.78dm.net/category/robot').map((e) => e.route),
        ['/78dm/category/robot'],
      );
      expect(run('https://www.78dm.net/').map((e) => e.route), ['/78dm']);
    });

    test('不跨子域名乱套规则', () {
      // github.com 的规则在 `.` 下，gist 那条不能跑到主页路径上
      final m = run('https://github.com/DIYgod/RSSHub/issues');
      expect(m.map((e) => e.route), ['/github/issue/DIYgod/RSSHub']);
      expect(run('https://github.com/DIYgod/RSSHub'), isEmpty);
    });

    test('source 里的 query 也能匹配', () {
      expect(
        run('https://www.example.com/search?q=flutter').map((e) => e.route),
        ['/example/keyword/flutter'],
      );
    });

    test('粘的是具体页面（多出一段）也能匹配，剩下那段拿来排序', () {
      // 规则里只写了 /:uid，真实地址却常带 /dynamic、/video 这种后缀
      final dynamicPage = run('https://space.bilibili.com/173323339/dynamic');
      expect(dynamicPage, isNotEmpty);
      expect(dynamicPage.first.route, '/bilibili/user/dynamic/173323339');

      final videoPage = run('https://space.bilibili.com/173323339/video');
      expect(videoPage.first.route, '/bilibili/user/video/173323339');
    });

    test('兜底的「首页」规则不会乱套到深层页面上', () {
      expect(run('https://www.root.example/some/deep/path'), isEmpty);
      expect(run('https://www.root.example/').map((e) => e.route), ['/root/feed']);
    });

    test('没规则的站点返回空', () {
      expect(run('https://nothing.example.org/x'), isEmpty);
    });

    test('规则拉不到时不报错，只是没有建议', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      final service = RssHubRules(db);
      expect(await service.match('https://space.bilibili.com/1'), isEmpty);
      expect(RssHubRules.cachedCount(db), 0);
    });

    test('落过库的规则直接能用，不用联网（放最后：会占住进程内缓存）', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      final cached = {
        'cache-test.example': {
          '_name': '缓存站',
          'www': [
            {
              'title': '专栏',
              'source': ['/:id'],
              'target': '/cache/:id',
            },
          ],
        },
      };
      db.setCached('rsshubRadarRules', jsonEncode(cached));
      db.setSetting(
        'rsshubRadarFetchedAt',
        '${DateTime.now().millisecondsSinceEpoch}',
      );

      // 一个实例都不配也不该联网
      final m = await RssHubRules(db).match('https://www.cache-test.example/42');
      expect(m.map((e) => e.route), ['/cache/42']);
      expect(m.first.label, '缓存站 · 专栏');
    });
  });

  group('手动导入站点规则', () {
    Map<String, dynamic> sample() => {
          'manual.example': {
            '_name': '手贴站',
            'www': [
              {
                'title': '专栏',
                'source': ['/:id'],
                'target': '/manual/:id',
              },
            ],
          },
        };

    test('粘 JSON 直接生效', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      final n = await RssHubRules(db).importRules(jsonEncode(sample()));
      expect(n, 1);
      expect(RssHubRules.cachedCount(db), 1);
      expect(RssHubRules.fetchedAt(db), isNotNull);

      final m = await RssHubRules(db).match('https://www.manual.example/7');
      expect(m.map((e) => e.route), ['/manual/7']);
    });

    test('粘地址：取回来用，并记住这个来源', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) {
        req.response.write(jsonEncode(sample()));
        req.response.close();
      });
      addTearDown(server.close);
      final url = 'http://127.0.0.1:${server.port}/api/radar/rules';

      final db = Db.forTesting(sqlite3.openInMemory());
      final n = await RssHubRules(db).importRules(url);
      expect(n, 1);
      expect(RssHubRules.customUrl(db), url);
      // 之后自动更新会优先用这个地址
      expect(RssHubRules(db).ruleUrls().first, url);
    });

    test('粘成网页（Cloudflare 验证页）会说清楚', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      await expectLater(
        RssHubRules(db).importRules(
          '<!DOCTYPE html><html><body>Just a moment...</body></html>',
        ),
        throwsA(predicate((e) => '$e'.contains('人机验证'))),
      );
    });

    test('内容不对时给出能看懂的话', () async {
      final db = Db.forTesting(sqlite3.openInMemory());
      await expectLater(
        RssHubRules(db).importRules('这不是规则'),
        throwsA(isA<RssHubRulesException>()),
      );
    });
  });

  group('cache 表兜底', () {
    test('热重载没跑新迁移也不会崩：用到时自己建表', () {
      final raw = sqlite3.openInMemory();
      final db = Db.forTesting(raw);
      // 模拟「库还停在旧版本，新迁移没机会跑」
      raw.execute('DROP TABLE cache');
      db.setCached('k', 'v');
      expect(db.cached('k'), 'v');
      expect(
        raw
            .select("SELECT name FROM sqlite_master WHERE type='table' AND name='cache'")
            .isNotEmpty,
        isTrue,
      );
    });

    test('规则地址：默认取当前实例，导入过自定义地址就优先它', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      expect(
        RssHubRules.suggestedUrl(db, 'https://rsshub.app/'),
        'https://rsshub.app/api/radar/rules',
      );
      db.setSetting('rsshubRadarUrl', 'https://mirror.example/api/radar/rules');
      expect(
        RssHubRules.suggestedUrl(db, 'https://rsshub.app'),
        'https://mirror.example/api/radar/rules',
      );
    });
  });
}
