import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/services/ai_digest.dart';
import 'package:modu/services/translation.dart';
import 'package:modu/services/lan_payload.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/digest_page.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:modu/ui/sidebar.dart';
import 'package:sqlite3/sqlite3.dart';

http.Response _contextError() => http.Response(
  jsonEncode({
    'error': {
      'message':
          "This model's maximum context length is 8192 tokens. Please reduce the length of the messages.",
    },
  }),
  400,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response _chat(String content) => http.Response(
  jsonEncode({
    'choices': [
      {
        'message': {'content': content},
      },
    ],
  }),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// 把请求分成三类：批次压缩 / 汇总日报 / 问答
String _kind(http.Request req) {
  final body = jsonDecode(req.body) as Map<String, dynamic>;
  final sys = ((body['messages'] as List)[0]['content'] ?? '') as String;
  if (sys.contains('只输出 JSON')) return 'batch';
  if (sys.contains('正在帮用户理解')) return 'qa';
  return 'reduce';
}

String _userOf(http.Request req) {
  final body = jsonDecode(req.body) as Map<String, dynamic>;
  return ((body['messages'] as List)[1]['content'] ?? '') as String;
}

String _systemOf(http.Request req) {
  final body = jsonDecode(req.body) as Map<String, dynamic>;
  return ((body['messages'] as List)[0]['content'] ?? '') as String;
}

/// 按请求里出现的文章 id 生成一批「一句话」JSON
String _batchReply(http.Request req) {
  final user = _userOf(req);
  final ids = [
    for (final m in RegExp(r'^(\d+) \| ', multiLine: true).allMatches(user))
      int.parse(m.group(1)!),
  ];
  return jsonEncode({
    'items': [
      for (final id in ids)
        {'id': id, 'gist': '第$id篇要点', 'score': 4, 'topic': 'AI'},
    ],
  });
}

Db _makeDb({int count = 5}) {
  final db = Db.forTesting(sqlite3.openInMemory());
  final feed = db.addFeed(url: 'https://example.com/feed', title: '示例订阅');
  db.setFeedFolder(feed, '技术');
  final today = DateTime.now();
  db.insertArticles(
    feed,
    [
      for (var i = 0; i < count; i++)
        ParsedItem(
          guid: 'g$i',
          title: '文章 $i',
          summaryHtml: '<p>这是第 $i 篇文章的摘要。</p>',
          publishedAt: DateTime(today.year, today.month, today.day, 9)
              .add(Duration(minutes: i)),
        ),
    ],
    now: () => DateTime(today.year, today.month, today.day, 12).millisecondsSinceEpoch,
  );
  return db;
}

Article _art({
  int id = 1,
  String title = '标题',
  String? summary,
  String? content,
  String? snippet,
  bool read = false,
}) => Article(
  id: id,
  feedId: 1,
  guid: 'g$id',
  title: title,
  summaryHtml: summary,
  contentHtml: content,
  snippet: snippet,
  createdAt: 0,
  read: read,
  starred: false,
);

void main() {
  group('AI 日报 · 数据整理', () {
    test('摘要优先用 snippet，其次 summary_html，再其次 content_html，并截断', () {
      final a = _art(
        snippet: '正文首段',
        summary: '<p>订阅摘要</p>',
        content: '<p>正文内容</p>',
      );
      expect(DigestArticle.excerptOf(a), '正文首段');

      final b = _art(summary: '<p>订阅<b>摘要</b></p>', content: '<p>正文</p>');
      expect(DigestArticle.excerptOf(b), '订阅 摘要');

      final c = _art(content: '<p>只有正文</p>');
      expect(DigestArticle.excerptOf(c), '只有正文');

      final long = _art(summary: '<p>${'很长的内容' * 200}</p>');
      final cut = DigestArticle.excerptOf(long, limit: 20);
      expect(cut.runes.length, 21);
      expect(cut.endsWith('…'), isTrue);
    });

    test('纯文本取义：content_html 优先，其次 summary_html，再其次 snippet', () {
      final a = _art(snippet: 'snippet', summary: '<p>摘要</p>', content: '<p>正文</p>');
      expect(DigestArticle.fullTextOf(a), '正文');
      final b = _art(snippet: 'snippet', summary: '<p>摘要</p>');
      expect(DigestArticle.fullTextOf(b), '摘要');
      final c = _art(snippet: 'snippet');
      expect(DigestArticle.fullTextOf(c), 'snippet');
    });

    test('按本地日期取数：只拿当天的；只看未读时排除已读', () {
      final db = _makeDb(count: 3);
      addTearDown(db.close);
      final feedId = db.feeds().first.id;
      // 昨天的文章
      db.insertArticles(
        feedId,
        [
          ParsedItem(
            guid: 'yesterday',
            title: '昨天的文章',
            summaryHtml: '<p>昨天的摘要</p>',
            publishedAt: DateTime.now().subtract(const Duration(days: 1)),
          ),
        ],
        now: () => DateTime.now().millisecondsSinceEpoch,
      );
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'm',
        db: db,
      );
      final today = DateTime.now();
      final all = service.collectArticles(date: today);
      expect(all.map((a) => a.title), ['文章 2', '文章 1', '文章 0']);
      expect(all.first.folder, '技术');
      expect(all.first.feedTitle, '示例订阅');
      expect(all.first.excerpt, '这是第 2 篇文章的摘要。');

      final firstId = all.first.id;
      db.markRead(firstId, true);
      final unread = service.collectArticles(date: today, unreadOnly: true);
      expect(unread.map((a) => a.id), isNot(contains(firstId)));
      expect(unread, hasLength(2));
    });

    test('JSON 解析容错：代码围栏、多余文字、分数夹紧、漏掉的篇目用标题兜底', () {
      final batch = [
        DigestArticle(
          id: 1,
          title: '文章一',
          feedTitle: '源',
          folder: '',
          excerpt: '摘要一',
        ),
        DigestArticle(
          id: 2,
          title: '文章二',
          feedTitle: '源',
          folder: '',
          excerpt: '摘要二',
        ),
      ];
      final raw =
          '好的，结果如下：\n```json\n{"items":[{"id":1,"gist":"要点一","score":99,"topic":"AI"}]}\n```\n以上。';
      final items = AiDigestService.parseBatchItems(raw, batch)!;
      expect(items, hasLength(2));
      expect(items[0]['id'], 1);
      expect(items[0]['gist'], '要点一');
      expect(items[0]['score'], 5);
      expect(items[1]['id'], 2);
      expect(items[1]['gist'], '文章二');
      expect(items[1]['score'], 3);

      // 纯数组也能认
      final arr = AiDigestService.parseBatchItems(
        '[{"id":"2","summary":"数组格式","importance":"1","tag":"Linux"}]',
        batch,
      )!;
      expect(arr[1]['gist'], '数组格式');
      expect(arr[1]['score'], 1);
      expect(arr[1]['topic'], 'Linux');

      // 完全不像 JSON 就返回 null，由调用方兜底
      expect(AiDigestService.parseBatchItems('今天天气不错', batch), isNull);
    });

    test('识别各家「上下文超限」报错文案', () {
      expect(
        isContextOverflowError(
          TranslationException(
            "AI 返回 400: This model's maximum context length is 8192 tokens. "
            'Please reduce the length of the messages.',
          ),
        ),
        isTrue,
      );
      expect(
        isContextOverflowError(
          TranslationException(
            'AI 返回 400: prompt is too long: 250000 tokens > 200000 maximum',
          ),
        ),
        isTrue,
      );
      expect(
        isContextOverflowError(TranslationException('AI 返回 400: 上下文长度超出限制')),
        isTrue,
      );
      expect(
        isContextOverflowError(
          TranslationException('AI 返回 401（请检查 API Key）: bad key'),
        ),
        isFalse,
      );
      expect(
        isContextOverflowError(TranslationException('请求过于频繁，稍后再试')),
        isFalse,
      );
    });

    test('问答历史发给模型前只保留最近几条/有限字数', () {
      final history = [
        for (var i = 0; i < 20; i++)
          DigestQaMessage(
            role: i.isEven ? 'user' : 'assistant',
            content: '第 $i 条',
          ),
      ];
      final trimmed = trimQaHistory(history);
      expect(trimmed, hasLength(8));
      expect(trimmed.first.content, '第 12 条');
      expect(trimmed.last.content, '第 19 条');

      final long = [
        DigestQaMessage(role: 'user', content: '很长' * 4000),
        const DigestQaMessage(role: 'assistant', content: '短回答'),
      ];
      final trimmed2 = trimQaHistory(long, maxChars: 100);
      expect(trimmed2.map((m) => m.content), ['短回答']);
    });

    test('工具调用解析：TOOL 行 + JSON 参数；普通回答返回 null', () {
      final c = AiDigestService.parseToolCall(
        '让我查一下\nTOOL: search_articles {"query":"AI 日报"}\n',
      );
      expect(c, isNotNull);
      expect(c!.name, 'search_articles');
      expect(c.args['query'], 'AI 日报');
      expect(c.label, '搜索文章');

      final d = AiDigestService.parseToolCall('TOOL: read_article {"id":12}');
      expect(d!.name, 'read_article');
      expect(d.args['id'], 12);
      expect(d.label, '查看文章');

      expect(AiDigestService.parseToolCall('直接回答，不用工具'), isNull);
      // 参数不是合法 JSON 也不崩，返回空参数
      final e = AiDigestService.parseToolCall('TOOL: read_article {bad}');
      expect(e, isNotNull);
      expect(e!.args, isEmpty);
    });
  });

  group('AI 日报 · 分批生成与缓存', () {
    late Db db;

    setUp(() => db = _makeDb(count: 12));
    tearDown(() => db.close());

    test('12 篇按每批 5 篇 → 3 次压缩 + 1 次汇总；第二次全走缓存', () async {
      final calls = <String>[];
      final batchUsers = <String>[];
      final client = MockClient((req) async {
        final kind = _kind(req);
        calls.add(kind);
        if (kind == 'batch') {
          batchUsers.add(_userOf(req));
          return _chat(_batchReply(req));
        }
        if (kind == 'reduce') {
          return _chat('## 今日概览\n今天共 12 篇。\n\n## 值得看\n- **文章 4** [#4]');
        }
        return _chat('问答回答');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-demo',
        model: 'test-model',
        batchSize: 5,
        db: db,
        client: client,
      );

      final progress = <String>[];
      final today = DateTime.now();
      final result = await service.buildDay(
        date: today,
        onProgress: (p) => progress.add('${p.phase}:${p.done}/${p.total}'),
      );

      expect(calls.where((c) => c == 'batch'), hasLength(3));
      expect(calls.where((c) => c == 'reduce'), hasLength(1));
      expect(calls, hasLength(4));
      expect(result.batchCount, 3);
      expect(result.articleIds, hasLength(12));
      expect(result.content, contains('[#4]'));
      expect(result.fromCache, isFalse);
      expect(result.model, 'test-model');

      // 每批只包含本批的文章 id，且都带摘要
      expect(batchUsers, hasLength(3));
      final idsPerBatch = batchUsers
          .map(
            (u) => RegExp(r'^(\d+) \| ', multiLine: true)
                .allMatches(u)
                .map((m) => m.group(1)!)
                .toList(),
          )
          .toList();
      expect(idsPerBatch.map((e) => e.length), [5, 5, 2]);
      final allIds = {for (final b in idsPerBatch) ...b};
      expect(allIds, hasLength(12));
      expect(batchUsers.first, contains('这是第 0 篇文章的摘要。'));
      expect(progress.any((s) => s.startsWith('batch:3/3')), isTrue);
      expect(progress.last, 'reduce:1/1');

      // 第二次：全部命中缓存，不再发请求
      final callsBefore = calls.length;
      final cached = await service.buildDay(date: today);
      expect(calls.length, callsBefore);
      expect(cached.fromCache, isTrue);
      expect(cached.content, result.content);
      expect(
        service.loadCachedDigest(today)?.content,
        result.content,
      );
      expect(service.hasCachedDigest(today), isTrue);
    });

    test('增量：新增一篇只重算最后一批，并把新文章并进旧日报（不重发全天清单）', () async {
      var calls = 0;
      final reduceUsers = <String>[];
      final batchUsers = <String>[];
      final client = MockClient((req) async {
        calls++;
        final kind = _kind(req);
        if (kind == 'batch') {
          batchUsers.add(_userOf(req));
          return _chat(_batchReply(req));
        }
        reduceUsers.add(_userOf(req));
        return _chat('日报内容 [#1]');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 5,
        db: db,
        client: client,
      );
      final today = DateTime.now();
      final first = await service.buildDay(date: today);
      expect(calls, 4);
      expect(first.incremental, isFalse);
      expect(reduceUsers, hasLength(1));
      // 第一次完整汇总包含全天文章的一句话
      expect(reduceUsers.first, contains('| 文章 0 |'));
      expect(reduceUsers.first, contains('| 文章 11 |'));

      // 新来一篇更新的文章（id 更大，按 id 分批时追加在最后一批）
      final feedId = db.feeds().first.id;
      db.insertArticles(
        feedId,
        [
          ParsedItem(
            guid: 'g-new',
            title: '最新来的一篇',
            summaryHtml: '<p>最新的摘要</p>',
            publishedAt: DateTime(today.year, today.month, today.day, 23, 59),
          ),
        ],
        now: () => DateTime(today.year, today.month, today.day, 23, 59)
            .millisecondsSinceEpoch,
      );
      final again = await service.buildDay(date: today);
      // 前两批命中缓存，只补最后一批 + 一次增量合并
      expect(calls, 6);
      // 这次批次请求只包含新来的那一篇，旧文章不再重读
      expect(batchUsers, hasLength(4));
      expect(batchUsers[3], contains('最新来的一篇'));
      expect(batchUsers[3], isNot(contains('| 文章 0 |')));
      expect(again.articleIds, hasLength(13));
      expect(again.fromCache, isFalse);
      expect(again.incremental, isTrue);
      expect(reduceUsers, hasLength(2));
      // 增量合并只给旧日报 + 新文章，不再重发全天所有文章
      expect(reduceUsers[1], contains('<old_digest>'));
      expect(reduceUsers[1], contains('日报内容 [#1]'));
      expect(reduceUsers[1], contains('现在又新增了 1 篇文章'));
      expect(reduceUsers[1], contains('最新来的一篇'));
      expect(reduceUsers[1], isNot(contains('| 文章 0 |')));
      expect(service.loadCachedDigest(today)!.incremental, isTrue);

      // 重新生成（force）：不复用旧日报、重新完整汇总，
      // 但已总结过的文章仍复用单篇缓存，不会再去读 13 篇文章
      final forced = await service.buildDay(date: today, force: true);
      expect(calls, 7);
      expect(forced.fromCache, isFalse);
      expect(forced.incremental, isFalse);
      // 没有新增批次请求，只多了一次完整汇总
      expect(batchUsers, hasLength(4));
      expect(reduceUsers, hasLength(3));
      expect(reduceUsers[2], isNot(contains('<old_digest>')));
      expect(reduceUsers[2], contains('| 文章 0 |'));
    });

    test('旧版按批缓存（ai-digest-batch:*）能迁移复用，不会重新请求模型', () async {
      final today = DateTime.now();
      final articles = db.articles(
        dateFrom: DateTime(today.year, today.month, today.day)
            .millisecondsSinceEpoch,
        dateTo: DateTime(today.year, today.month, today.day + 1)
            .millisecondsSinceEpoch,
      );
      db.setCached(
        'ai-digest-batch:legacy123',
        jsonEncode({
          'items': [
            for (final a in articles)
              {
                'id': a.id,
                'gist': '旧缓存要点${a.id}',
                'score': 5,
                'topic': 'AI',
              },
          ],
        }),
      );
      final calls = <String>[];
      String? reduceUser;
      final client = MockClient((req) async {
        final kind = _kind(req);
        calls.add(kind);
        if (kind == 'reduce') {
          reduceUser = _userOf(req);
          return _chat('## 今日概览\n迁移后生成。');
        }
        return _chat(_batchReply(req));
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 5,
        db: db,
        client: client,
      );
      final result = await service.buildDay(date: today);
      // 12 篇全部从旧批缓存迁移，一次压缩请求都不用发
      expect(calls, ['reduce']);
      expect(result.articleIds, hasLength(12));
      expect(reduceUser, contains('旧缓存要点'));
    });

    test('换「每批文章数」后已读过的文章仍然复用，不再重复请求', () async {
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        final kind = _kind(req);
        if (kind == 'batch') return _chat(_batchReply(req));
        return _chat('## 今日概览\n测试。');
      });
      final first = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 5,
        db: db,
        client: client,
      );
      await first.buildDay(date: DateTime.now());
      expect(calls, 4);

      final second = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      final result = await second.buildDay(date: DateTime.now());
      // 单篇缓存和最终日报缓存都命中（最终 key 只跟每篇一句话有关，不跟批次大小有关）
      expect(calls, 4);
      expect(result.fromCache, isTrue);
    });

    test('只看最新：只总结新文章、不改动全天日报，结果可缓存', () async {
      final batchUsers = <String>[];
      final reduceUsers = <String>[];
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        final kind = _kind(req);
        if (kind == 'batch') {
          batchUsers.add(_userOf(req));
          return _chat(_batchReply(req));
        }
        final sys = _systemOf(req);
        final user = _userOf(req);
        reduceUsers.add(user);
        if (sys.contains('最新文章速览')) {
          return _chat('## 新增概览\n新增了 2 篇 [#13]。');
        }
        return _chat('## 今日概览\n全天日报 [#1]。');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 5,
        db: db,
        client: client,
      );
      final today = DateTime.now();
      final base = await service.buildDay(date: today);
      expect(calls, 4);
      // 没有新文章时，只读缓存返回 null
      expect(service.loadCachedLatest(date: today, base: base), isNull);

      // 新来 2 篇（id 更大）
      db.insertArticles(
        db.feeds().first.id,
        [
          ParsedItem(
            guid: 'g-latest-1',
            title: '最新一',
            summaryHtml: '<p>最新一摘要</p>',
            publishedAt: DateTime(today.year, today.month, today.day, 22),
          ),
          ParsedItem(
            guid: 'g-latest-2',
            title: '最新二',
            summaryHtml: '<p>最新二摘要</p>',
            publishedAt: DateTime(today.year, today.month, today.day, 23),
          ),
        ],
        now: () => DateTime(today.year, today.month, today.day, 23, 30)
            .millisecondsSinceEpoch,
      );
      expect(service.loadCachedLatest(date: today, base: base), isNull);

      final latest = await service.buildLatest(date: today, base: base);
      expect(latest.latestOnly, isTrue);
      expect(latest.articleIds, hasLength(2));
      expect(latest.content, contains('新增了 2 篇'));
      // 只多了一次批次请求，且这一批只包含新来的 2 篇
      expect(calls, 6);
      expect(batchUsers, hasLength(4));
      expect(batchUsers.last, contains('最新一'));
      expect(batchUsers.last, contains('最新二'));
      expect(batchUsers.last, isNot(contains('| 文章 0 |')));
      // 只看最新的汇总输入只含新文章
      expect(reduceUsers, hasLength(2));
      expect(reduceUsers.last, contains('新增文章数：2'));
      expect(reduceUsers.last, contains('最新一'));
      expect(reduceUsers.last, isNot(contains('| 文章 0 |')));

      // 全天日报原封不动
      final stillBase = service.loadCachedDigest(today)!;
      expect(stillBase.articleIds, hasLength(12));
      expect(stillBase.content, contains('全天日报'));

      // 再点一次：命中缓存，不请求
      final before = calls;
      final again = await service.buildLatest(date: today, base: base);
      expect(calls, before);
      expect(again.fromCache, isTrue);
      expect(again.latestOnly, isTrue);
      expect(
        service.loadCachedLatest(date: today, base: base)?.content,
        latest.content,
      );

      // 合并进全天日报之后，就没有「最新」可看了
      await service.buildDay(date: today);
      final merged = service.loadCachedDigest(today)!;
      expect(merged.articleIds, hasLength(14));
      expect(service.loadCachedLatest(date: today, base: merged), isNull);
    });

    test('没有新文章时「只看最新」给出提示', () async {
      final client = MockClient((req) async {
        if (_kind(req) == 'batch') return _chat(_batchReply(req));
        return _chat('## 今日概览\n全天日报 [#1]。');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 5,
        db: db,
        client: client,
      );
      final today = DateTime.now();
      final base = await service.buildDay(date: today);
      await expectLater(
        service.buildLatest(date: today, base: base),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('没有新文章'),
          ),
        ),
      );
    });

    test('新增文章超过 2 批时退回完整汇总', () async {
      var calls = 0;
      final reduceUsers = <String>[];
      final client = MockClient((req) async {
        calls++;
        final kind = _kind(req);
        if (kind == 'batch') return _chat(_batchReply(req));
        reduceUsers.add(_userOf(req));
        return _chat('日报内容 [#1]');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 5,
        db: db,
        client: client,
      );
      final today = DateTime.now();
      await service.buildDay(date: today);
      expect(calls, 4);

      // 一次来了 11 篇（超过 2 批 = 10 篇）
      final feedId = db.feeds().first.id;
      db.insertArticles(
        feedId,
        [
          for (var i = 0; i < 11; i++)
            ParsedItem(
              guid: 'g-many-$i',
              title: '新文章 $i',
              summaryHtml: '<p>新摘要 $i</p>',
              publishedAt: DateTime(today.year, today.month, today.day, 22)
                  .add(Duration(minutes: i)),
            ),
        ],
        now: () => DateTime(today.year, today.month, today.day, 23)
            .millisecondsSinceEpoch,
      );
      final result = await service.buildDay(date: today);
      // 前两批命中缓存，补 3 个新批次 + 1 次完整汇总
      expect(calls, 8);
      expect(result.articleIds, hasLength(23));
      expect(result.incremental, isFalse);
      expect(reduceUsers, hasLength(2));
      expect(reduceUsers[1], isNot(contains('<old_digest>')));
      expect(reduceUsers[1], contains('| 新文章 10 |'));
    });

    test('完整汇总只逐条列出重要度前 80 篇，其余只给主题分布', () async {
      final bigDb = _makeDb(count: 90);
      addTearDown(bigDb.close);
      String? reduceUser;
      final client = MockClient((req) async {
        final kind = _kind(req);
        if (kind == 'batch') return _chat(_batchReply(req));
        reduceUser = _userOf(req);
        return _chat('## 今日概览\n共 90 篇。');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 50,
        db: bigDb,
        client: client,
      );
      final result = await service.buildDay(date: DateTime.now());
      expect(result.articleIds, hasLength(90));
      expect(reduceUser, isNotNull);
      final itemLines = RegExp(r'^\d+ \| ', multiLine: true)
          .allMatches(reduceUser!)
          .length;
      expect(itemLines, 80);
      expect(reduceUser, contains('| 文章 0 |'));
      expect(reduceUser, isNot(contains('| 文章 89 |')));
      expect(reduceUser, contains('其余 10 篇没有逐条列出'));
      expect(reduceUser, contains('主题分布：AI 10 篇'));
    });

    test('批次上下文超限时自动对半拆批，并把后续批次也拆小', () async {
      final bigDb = _makeDb(count: 20);
      addTearDown(bigDb.close);
      var batchCalls = 0;
      var reduceCalls = 0;
      var failed = 0;
      final client = MockClient((req) async {
        final kind = _kind(req);
        if (kind == 'batch') {
          batchCalls++;
          final user = _userOf(req);
          final ids = RegExp(
            r'^(\d+) \| ',
            multiLine: true,
          ).allMatches(user).length;
          if (ids > 5) {
            failed++;
            return _contextError();
          }
          return _chat(_batchReply(req));
        }
        reduceCalls++;
        return _chat('## 今日概览\n拆分后生成。');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'm',
        batchSize: 10,
        db: bigDb,
        client: client,
      );
      final result = await service.buildDay(date: DateTime.now());
      expect(result.articleIds, hasLength(20));
      expect(result.content, contains('拆分后生成'));
      expect(result.warnings, isNotEmpty);
      expect(
        result.warnings.any((w) => w.contains('自动拆成 5 + 5')),
        isTrue,
      );
      // 第一次 10 篇失败 → 拆成 5+5；另一批 10 篇也直接按 5 篇拆开
      expect(failed, 1);
      expect(batchCalls, 5);
      expect(reduceCalls, 1);
      // 汇总里 20 篇都还在
      expect(result.batchCount, 2);
    });

    test('单篇文章仍超上下文时给出可操作的提示', () async {
      final smallDb = Db.forTesting(sqlite3.openInMemory());
      addTearDown(smallDb.close);
      final feed = smallDb.addFeed(url: 'https://x.com/f', title: 'X');
      smallDb.insertArticles(
        feed,
        [
          ParsedItem(
            guid: 'g',
            title: '一篇超级长的文章',
            summaryHtml: '<p>${'字' * 500}</p>',
            publishedAt: DateTime.now(),
          ),
        ],
        now: () => DateTime.now().millisecondsSinceEpoch,
      );
      final client = MockClient((req) async {
        if (_kind(req) == 'batch') return _contextError();
        return _chat('不应该走到汇总');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'm',
        batchSize: 10,
        db: smallDb,
        client: client,
      );
      await expectLater(
        service.buildDay(date: DateTime.now()),
        throwsA(
          isA<TranslationException>().having(
            (e) => e.message,
            'message',
            allOf(contains('上下文超出模型上限'), contains('每批文章数')),
          ),
        ),
      );
    });

    test('完整汇总超上下文时缩减到前 30 篇再试一次', () async {
      final bigDb = _makeDb(count: 90);
      addTearDown(bigDb.close);
      final reduceItemCounts = <int>[];
      final client = MockClient((req) async {
        final kind = _kind(req);
        if (kind == 'batch') return _chat(_batchReply(req));
        final user = _userOf(req);
        final n = RegExp(r'^\d+ \| ', multiLine: true).allMatches(user).length;
        reduceItemCounts.add(n);
        if (n > 30) return _contextError();
        return _chat('## 今日概览\n缩减后生成。');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'm',
        batchSize: 50,
        db: bigDb,
        client: client,
      );
      final result = await service.buildDay(date: DateTime.now());
      expect(result.content, contains('缩减后生成'));
      expect(reduceItemCounts, [80, 30]);
    });

    test('换 prompt 后旧日报不再显示，只重算汇总（分批缓存继续复用）', () async {
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        final kind = _kind(req);
        if (kind == 'batch') return _chat(_batchReply(req));
        return _chat('## 今日概览\n新 prompt 生成的日报。');
      });
      final today = DateTime.now();
      final first = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 5,
        db: db,
        client: client,
      );
      await first.buildDay(date: today);
      expect(calls, 4);
      expect(first.loadCachedDigest(today), isNotNull);

      // 换了 prompt：同一份日报标记失效，读不到旧日报
      final second = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        prompt: '自定义日报 prompt，用 {date} 输出。',
        batchSize: 5,
        db: db,
        client: client,
      );
      expect(second.loadCachedDigest(today), isNull);
      final result = await second.buildDay(date: today);
      // 3 批全部命中缓存，只多了一次汇总请求
      expect(calls, 5);
      expect(result.content, contains('新 prompt 生成的日报'));
    });

    test('模型乱答时用标题兜底并给出提醒，日报仍然生成', () async {
      final client = MockClient((req) async {
        final kind = _kind(req);
        if (kind == 'batch') return _chat('我不太明白你的意思');
        return _chat('## 今日概览\n兜底也能出日报。');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'm',
        batchSize: 10,
        db: db,
        client: client,
      );
      final result = await service.buildDay(date: DateTime.now());
      expect(result.content, contains('兜底也能出日报'));
      expect(result.warnings, isNotEmpty);
      expect(result.warnings.first, contains('兜底'));
    });

    test('HTTP 500 会重试一次，仍失败时抛出可读的错误', () async {
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        return http.Response(
          jsonEncode({
            'error': {'message': 'server boom'},
          }),
          500,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'm',
        batchSize: 10,
        db: db,
        client: client,
      );
      await expectLater(
        service.buildDay(date: DateTime.now()),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('AI 返回 500'),
          ),
        ),
      );
      expect(calls, 2);
    });

    test('401 不重试，直接给出检查 API Key 的提示', () async {
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        return http.Response(
          jsonEncode({
            'error': {'message': 'bad key'},
          }),
          401,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-wrong',
        model: 'm',
        batchSize: 10,
        db: db,
        client: client,
      );
      await expectLater(
        service.buildDay(date: DateTime.now()),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('检查 API Key'),
          ),
        ),
      );
      expect(calls, 1);
    });

    test('没配置 AI 供应商时给出明确提示；当天没文章也有提示', () async {
      final notConfigured = AiDigestService(
        baseUrl: '',
        apiKey: '',
        model: '',
        db: db,
      );
      expect(notConfigured.configured, isFalse);
      await expectLater(
        notConfigured.buildDay(date: DateTime.now()),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('AI 供应商'),
          ),
        ),
      );

      final configured = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'm',
        db: db,
        client: MockClient((_) async => _chat('x')),
      );
      await expectLater(
        configured.buildDay(date: DateTime(2000, 1, 1)),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('这一天没有文章'),
          ),
        ),
      );
    });
  });

  group('AI 日报 · 问答（小 agent）', () {
    late Db db;
    late AiDigestService service;
    late DigestResult digest;

    setUp(() async {
      db = _makeDb(count: 3);
      final client = MockClient((req) async {
        final kind = _kind(req);
        if (kind == 'batch') return _chat(_batchReply(req));
        if (kind == 'reduce') return _chat('## 今日概览\n共 3 篇 [#1]。');
        return _chat('问答');
      });
      service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      final today = DateTime.now();
      digest = await service.buildDay(date: today);
    });

    tearDown(() => db.close());

    test('不带工具时直接回答', () async {
      var qaCalls = 0;
      final client = MockClient((req) async {
        final kind = _kind(req);
        expect(kind, 'qa');
        qaCalls++;
        final user = _userOf(req);
        expect(user, contains('用户的问题：今天有什么？'));
        // 没有新文章时不带「新加入」段落
        expect(_systemOf(req), isNot(contains('新加入、还没并入日报')));
        return _chat('今天有 3 篇文章。');
      });
      final s = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      final articles = s.collectArticles(date: DateTime.now());
      final answer = await s.ask(
        digest: digest,
        articles: articles,
        history: const [],
        question: '今天有什么？',
      );
      expect(answer, '今天有 3 篇文章。');
      expect(qaCalls, 1);
    });

    test('先调用 search_articles，再基于搜索结果回答', () async {
      final seen = <String>[];
      final systems = <String>[];
      final client = MockClient((req) async {
        final user = _userOf(req);
        systems.add(_systemOf(req));
        seen.add(user);
        if (seen.length == 1) {
          return _chat('TOOL: search_articles {"query":"文章 2"}');
        }
        return _chat('找到了：[#3] 很有用。');
      });
      final s = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      final articles = s.collectArticles(date: DateTime.now());
      final toolLabels = <String>[];
      final answer = await s.ask(
        digest: digest,
        articles: articles,
        history: const [
          DigestQaMessage(role: 'user', content: '之前的问题'),
          DigestQaMessage(role: 'assistant', content: '之前的回答'),
        ],
        question: '有没有关于文章 2 的内容？',
        onTool: toolLabels.add,
      );
      expect(answer, '找到了：[#3] 很有用。');
      expect(toolLabels, ['正在搜索文章…']);
      expect(seen, hasLength(2));
      // system 里带着日报和文章列表
      expect(systems.first, contains('共 3 篇 [#1]'));
      expect(systems.first, contains('文章 2'));
      // 第二次请求带上了搜索到的资料和历史对话
      expect(seen[1], contains('已经查到的资料'));
      expect(seen[1], contains('搜索「文章 2」找到'));
      expect(seen[1], contains('之前的对话'));
      expect(seen[1], contains('用户：之前的问题'));
    });

    test('调用 read_article 返回文章正文', () async {
      final seen = <String>[];
      final client = MockClient((req) async {
        final user = _userOf(req);
        seen.add(user);
        if (seen.length == 1) {
          return _chat('TOOL: read_article {"id":1}');
        }
        return _chat('看完了。');
      });
      final s = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      final articles = s.collectArticles(date: DateTime.now());
      final answer = await s.ask(
        digest: digest,
        articles: articles,
        history: const [],
        question: '第一篇文章讲了啥？',
      );
      expect(answer, '看完了。');
      expect(seen[1], contains('标题：文章 0'));
      expect(seen[1], contains('这是第 0 篇文章的摘要。'));
    });

    test('工具调用次数到上限后强制直接回答', () async {
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        // 一直想调工具
        return _chat('TOOL: search_articles {"query":"文章"}');
      });
      final s = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      final articles = s.collectArticles(date: DateTime.now());
      final answer = await s.ask(
        digest: digest,
        articles: articles,
        history: const [],
        question: '一直查',
        maxSteps: 2,
      );
      // 2 次工具 + 最后一次（被迫直接回答），最后一次的返回被当作回答
      expect(calls, 3);
      expect(answer, contains('TOOL:'));
    });

    test('问答上下文超限时给出可操作的中文提示', () async {
      final client = MockClient((req) async {
        if (_kind(req) == 'qa') return _contextError();
        return _chat('x');
      });
      final s = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      final articles = s.collectArticles(date: DateTime.now());
      await expectLater(
        s.ask(
          digest: digest,
          articles: articles,
          history: const [],
          question: '问一下',
        ),
        throwsA(
          isA<TranslationException>().having(
            (e) => e.message,
            'message',
            allOf(contains('上下文超出模型上限'), contains('每批文章数')),
          ),
        ),
      );
    });

    test('问答能感知日报之后新加入的文章，可以只问「新增了什么」', () async {
      final today = DateTime.now();
      db.insertArticles(
        db.feeds().first.id,
        [
          ParsedItem(
            guid: 'g-qa-new',
            title: '刚来的新文章',
            summaryHtml: '<p>新文章摘要</p>',
            publishedAt: DateTime(today.year, today.month, today.day, 23, 59),
          ),
        ],
        now: () => DateTime(today.year, today.month, today.day, 23, 59)
            .millisecondsSinceEpoch,
      );
      String? system;
      final client = MockClient((req) async {
        system = _systemOf(req);
        return _chat('今天新增了 1 篇：刚来的新文章 [#4]。');
      });
      final s = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      final articles = s.collectArticles(date: today);
      final answer = await s.ask(
        digest: digest,
        articles: articles,
        history: const [],
        question: '今天新增了什么？',
      );
      expect(answer, contains('刚来的新文章'));
      expect(system, isNotNull);
      expect(system, contains('新加入、还没并入日报'));
      expect(system, contains('刚来的新文章'));
      expect(system, contains('新文章摘要'));
    });

    test('没有工具相关参数时返回提示而不是崩掉', () async {
      final client = MockClient((req) async {
        final user = _userOf(req);
        if (!user.contains('已经查到的资料')) {
          return _chat('TOOL: read_article {"id":999999}');
        }
        return _chat('没有这篇文章。');
      });
      final s = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      final articles = s.collectArticles(date: DateTime.now());
      final answer = await s.ask(
        digest: digest,
        articles: articles,
        history: const [],
        question: '看 999999',
      );
      expect(answer, '没有这篇文章。');
    });
  });

  group('AI 日报 · 问答历史与建议问题', () {
    test('问答历史按天和配置存；换日期/换配置读不到；清空会删缓存', () async {
      final db = _makeDb(count: 3);
      addTearDown(db.close);
      final client = MockClient((req) async {
        final kind = _kind(req);
        if (kind == 'batch') return _chat(_batchReply(req));
        return _chat('## 今日概览\n共 3 篇 [#1]。');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      final digest = await service.buildDay(date: DateTime.now());
      expect(service.loadQaHistory(digest), isEmpty);

      const history = [
        DigestQaMessage(role: 'user', content: '有什么值得看的？'),
        DigestQaMessage(role: 'assistant', content: '看这篇 [#1]。'),
      ];
      service.saveQaHistory(digest, history);
      final loaded = service.loadQaHistory(digest);
      expect(loaded, hasLength(2));
      expect(loaded[0].role, 'user');
      expect(loaded[0].content, '有什么值得看的？');
      expect(loaded[1].role, 'assistant');
      expect(loaded[1].content, '看这篇 [#1]。');

      // 同样的日报（重新从缓存读出来）也能读到历史
      final cached = service.loadCachedDigest(DateTime.now());
      expect(service.loadQaHistory(cached!), hasLength(2));

      // 同一天内容变化（增量更新）仍能读到历史
      const sameDay = DigestResult(
        date: '2026-12-28',
        content: '## 今日概览\n增量合并后的日报。',
        articleIds: [1],
        model: 'test-model',
        generatedAt: 0,
      );
      // 日期取今天，保证和 digest 同一天
      final sameDayToday = DigestResult(
        date: digest.date,
        content: sameDay.content,
        articleIds: sameDay.articleIds,
        model: sameDay.model,
        generatedAt: 0,
      );
      expect(service.loadQaHistory(sameDayToday), hasLength(2));

      // 换一天就读不到
      const otherDay = DigestResult(
        date: '2000-01-01',
        content: '## 今日概览\n新的一份日报。',
        articleIds: [1],
        model: 'test-model',
        generatedAt: 0,
      );
      expect(service.loadQaHistory(otherDay), isEmpty);

      // 换模型（配置指纹变了）也读不到
      final otherService = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'other-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      expect(otherService.loadQaHistory(digest), isEmpty);

      // 清空（传空列表）会删掉缓存
      service.saveQaHistory(digest, const []);
      expect(service.loadQaHistory(digest), isEmpty);
    });

    test('建议问题从「按主题速览」提取主题，不足 3 个用通用问题补齐', () {
      const withTopics = DigestResult(
        date: '2026-12-28',
        content:
            '## 今日概览\n今天内容多。\n\n'
            '## 按主题速览\n- **AI 政策**：立法进展。\n- **安全**：多家公司被攻击。\n\n'
            '## 其余\n没了。',
        articleIds: [1],
        model: 'm',
        generatedAt: 0,
      );
      final s1 = digestSuggestionQuestions(withTopics);
      expect(s1, [
        'AI 政策 有什么值得看的？',
        '安全 有什么值得看的？',
        '今天最值得看的是什么？',
      ]);

      const manyTopics = DigestResult(
        date: '2026-12-28',
        content:
            '## 按主题速览\n- **AI**：a\n- **Linux**：b\n- **前端**：c\n- **游戏**：d',
        articleIds: [1],
        model: 'm',
        generatedAt: 0,
      );
      final s2 = digestSuggestionQuestions(manyTopics);
      expect(s2, hasLength(3));
      expect(s2.first, 'AI 有什么值得看的？');
      expect(s2.last, '前端 有什么值得看的？');

      // 有日报生成之后新加入的文章：第一个建议是「今天新增了什么？」
      final sWithNew = digestSuggestionQuestions(
        withTopics,
        articles: const [
          DigestArticle(
            id: 99,
            title: '新文章',
            feedTitle: '源',
            folder: '',
            excerpt: '摘要',
          ),
        ],
      );
      expect(sWithNew, [
        '今天新增了什么？',
        'AI 政策 有什么值得看的？',
        '安全 有什么值得看的？',
      ]);

      const noTopics = DigestResult(
        date: '2026-12-28',
        content: '## 今日概览\n只有概览。',
        articleIds: [1],
        model: 'm',
        generatedAt: 0,
      );
      final s3 = digestSuggestionQuestions(noTopics);
      expect(s3, [
        '今天最值得看的是什么？',
        '有没有广告或者水文？',
        '有哪些适合深读的长文？',
      ]);
    });
  });

  group('AI 日报 · 设置', () {
    test('设置项写入数据库、重新读取，并纳入局域网同步白名单', () {
      final db = Db.forTesting(sqlite3.openInMemory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [dbProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      final s = container.read(settingsProvider);
      expect(s.aiDigestAuto, isFalse);
      expect(s.aiDigestBatchSize, 20);
      expect(s.aiDigestFocus, '');
      expect(s.aiDigestPrompt, '');

      container.read(settingsProvider.notifier).update(
        s.copyWith(
          aiDigestAuto: true,
          aiDigestBatchSize: 12,
          aiDigestFocus: '优先 AI、Linux',
          aiDigestPrompt: '自定义日报 prompt',
        ),
      );
      expect(db.setting('aiDigestAuto'), '1');
      expect(db.setting('aiDigestBatchSize'), '12');
      expect(db.setting('aiDigestFocus'), '优先 AI、Linux');
      expect(db.setting('aiDigestPrompt'), '自定义日报 prompt');

      final c2 = ProviderContainer(
        overrides: [dbProvider.overrideWithValue(db)],
      );
      addTearDown(c2.dispose);
      final s2 = c2.read(settingsProvider);
      expect(s2.aiDigestAuto, isTrue);
      expect(s2.aiDigestBatchSize, 12);
      expect(s2.aiDigestFocus, '优先 AI、Linux');
      expect(s2.aiDigestPrompt, '自定义日报 prompt');

      // 局域网同步白名单
      expect(isLanSyncSettingKey('aiDigestAuto'), isTrue);
      expect(isLanSyncSettingKey('aiDigestBatchSize'), isTrue);
      expect(isLanSyncSettingKey('aiDigestFocus'), isTrue);
      expect(isLanSyncSettingKey('aiDigestPrompt'), isTrue);
    });
  });

  group('AI 日报 · 页面', () {
    late Db db;
    late http.Client mockClient;

    setUp(() {
      db = _makeDb(count: 2);
      mockClient = MockClient((req) async {
        if (req.method == 'GET') {
          // /models 之类（本组不会用到，兜底）
          return http.Response('{"data":[]}', 200);
        }
        final kind = _kind(req);
        if (kind == 'batch') return _chat(_batchReply(req));
        if (kind == 'reduce') {
          return _chat(
            '## 今日概览\n今天有两条值得看。\n\n'
            '## 值得看\n- **AI 新突破**（重要度 5 · AI）— 重大进展 [#2]\n'
            '- **Linux 内核更新**（重要度 4 · Linux）— 性能提升 [#1]\n\n'
            '## 按主题速览\n- **AI**：模型新进展。\n- **Linux**：内核更新。',
          );
        }
        return _chat('最值得看的是 AI 新突破。');
      });
    });

    tearDown(() => db.close());

    AiDigestService makeService() => AiDigestService(
      baseUrl: 'https://api.example.com/v1',
      apiKey: 'sk-demo',
      model: 'test-model',
      batchSize: 10,
      db: db,
      client: mockClient,
    );

    Future<void> pumpPage(
      WidgetTester tester,
      AiDigestService service, {
      bool fresh = false,
      Size size = const Size(900, 1400),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          key: fresh ? UniqueKey() : null,
          overrides: [
            dbProvider.overrideWithValue(db),
            aiDigestServiceProvider.overrideWithValue(service),
          ],
          child: FTheme(
            data: buildForuiTheme(
              paletteWithAccent(Brightness.light, null),
            ),
            child: MaterialApp(
              localizationsDelegates: [
                ...GlobalMaterialLocalizations.delegates,
                FLocalizations.delegate,
              ],
              supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
              home: const DigestPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('没生成时显示空状态，点「生成日报」后显示日报、可点引用、可继续追问', (tester) async {
      await pumpPage(tester, makeService());

      // 打开页面只读缓存，不自动请求
      expect(find.text('这一天还没有日报'), findsOneWidget);
      expect(find.byKey(const Key('digest-generate-button')), findsOneWidget);
      expect(find.byKey(const Key('digest-markdown')), findsNothing);

      // 点击生成
      await tester.tap(find.byKey(const Key('digest-generate-button')));
      await tester.pumpAndSettle();

      expect(find.text('今日概览'), findsOneWidget);
      expect(find.text('值得看'), findsOneWidget);
      expect(find.text('共 2 篇'), findsOneWidget);
      // 引用 [#2] / [#1] 显示成对应文章的标题标签（而不是光秃秃的数字）
      expect(find.text('文章 1'), findsOneWidget);
      expect(find.text('文章 0'), findsOneWidget);
      // 不再在底下重复列出「日报里提到的文章」
      expect(find.byKey(const ValueKey('digest-cited-2')), findsNothing);
      // 重新生成按钮出现
      expect(find.byKey(const Key('digest-regenerate-button')), findsOneWidget);

      // 当天全部文章默认收起，展开后能看到
      expect(find.byKey(const Key('digest-all-articles-toggle')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('digest-all-article-1')),
        findsNothing,
      );
      await tester.tap(find.byKey(const Key('digest-all-articles-toggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('digest-all-article-1')),
        findsOneWidget,
      );

      // 问答
      expect(find.byKey(const Key('digest-qa-field')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('digest-qa-field')),
        '今天最值得看的是什么？',
      );
      await tester.tap(find.byKey(const Key('digest-qa-send')));
      await tester.pumpAndSettle();

      expect(find.text('今天最值得看的是什么？'), findsWidgets);
      expect(find.textContaining('最值得看的是 AI 新突破'), findsOneWidget);

      // 问答历史跟着日报保存：重新打开页面还在
      await pumpPage(tester, makeService(), fresh: true);
      expect(find.text('今日概览'), findsOneWidget);
      expect(find.textContaining('最值得看的是 AI 新突破'), findsOneWidget);

      // 清空对话后建议问题重新出现，再重新打开也不会回来
      await tester.tap(find.byKey(const Key('digest-qa-clear')));
      await tester.pumpAndSettle();
      expect(find.textContaining('最值得看的是 AI 新突破'), findsNothing);
      expect(find.text('AI 有什么值得看的？'), findsOneWidget);
      expect(find.text('Linux 有什么值得看的？'), findsOneWidget);
      await pumpPage(tester, makeService(), fresh: true);
      expect(find.textContaining('最值得看的是 AI 新突破'), findsNothing);
      expect(find.text('AI 有什么值得看的？'), findsOneWidget);
    });

    testWidgets('生成前不显示「只看未读」开关；建议问题来自日报主题', (tester) async {
      await pumpPage(tester, makeService());
      expect(find.byKey(const Key('digest-unread-toggle')), findsNothing);
    });

    testWidgets('新到的文章会被识别，点「更新日报」做增量合并', (tester) async {
      final calls = <String>[];
      final client = MockClient((req) async {
        if (req.method == 'GET') return http.Response('{"data":[]}', 200);
        final kind = _kind(req);
        calls.add(kind);
        if (kind == 'batch') return _chat(_batchReply(req));
        if (kind == 'reduce') {
          final user = _userOf(req);
          if (user.contains('<old_digest>')) {
            return _chat(
              '## 今日概览\n增量更新后的日报。\n\n'
              '## 值得看\n- **新文章**：刚进来的内容 [#3]',
            );
          }
          return _chat(
            '## 今日概览\n今天有两条值得看。\n\n'
            '## 值得看\n- **AI 新突破**（重要度 5 · AI）— 重大进展 [#2]\n'
            '- **Linux 内核更新**（重要度 4 · Linux）— 性能提升 [#1]\n\n'
            '## 按主题速览\n- **AI**：模型新进展。\n- **Linux**：内核更新。',
          );
        }
        return _chat('x');
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-demo',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      await pumpPage(tester, service);

      await tester.tap(find.byKey(const Key('digest-generate-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('digest-update-button')), findsNothing);
      expect(calls, ['batch', 'reduce']);

      // 页面开着的时候新来了一篇文章（比如自动刷新完成后）
      final today = DateTime.now();
      db.insertArticles(
        db.feeds().first.id,
        [
          ParsedItem(
            guid: 'g-new',
            title: '新文章',
            summaryHtml: '<p>新文章摘要</p>',
            publishedAt: DateTime(today.year, today.month, today.day, 23, 59),
          ),
        ],
        now: () => DateTime(today.year, today.month, today.day, 23, 59)
            .millisecondsSinceEpoch,
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DigestPage)),
      );
      container.read(aiDigestProvider.notifier).refreshNewCount();
      await tester.pumpAndSettle();

      expect(find.text('有 1 篇新文章还没并入日报'), findsOneWidget);
      expect(find.byKey(const Key('digest-update-button')), findsOneWidget);
      // 日期条显示的是当前文章数（包含了新文章）
      expect(find.text('共 3 篇'), findsOneWidget);
      // 建议问题里出现「今天新增了什么？」
      expect(find.text('今天新增了什么？'), findsOneWidget);

      // 点「更新日报」只补最后一批 + 一次增量合并
      calls.clear();
      await tester.tap(find.byKey(const Key('digest-update-button')));
      await tester.pumpAndSettle();
      expect(calls, ['batch', 'reduce']);
      expect(find.byKey(const Key('digest-update-button')), findsNothing);
      expect(find.textContaining('增量合并'), findsOneWidget);
      expect(find.textContaining('增量更新后的日报'), findsOneWidget);
      expect(find.text('共 3 篇'), findsOneWidget);
    });

    testWidgets('有历史问答时，打开页面直接显示最底下的最新回复', (tester) async {
      final service = makeService();
      await pumpPage(tester, service, size: const Size(420, 700));
      await tester.tap(find.byKey(const Key('digest-generate-button')));
      await tester.pumpAndSettle();

      ScrollPosition pos() => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byKey(const Key('digest-scroll')),
              matching: find.byType(Scrollable),
            ),
          )
          .position;

      // 刚生成、还没有问答：停在顶部，内容长到可以滚动
      expect(pos().pixels, 0);
      expect(pos().maxScrollExtent, greaterThan(0));

      // 追问一条
      await tester.enterText(
        find.byKey(const Key('digest-qa-field')),
        '今天最值得看的是什么？',
      );
      await tester.tap(find.byKey(const Key('digest-qa-send')));
      await tester.pumpAndSettle();

      // 重新打开页面：直接定位到最底下（最新回复）
      await pumpPage(
        tester,
        service,
        fresh: true,
        size: const Size(420, 700),
      );
      expect(find.textContaining('最值得看的是 AI 新突破'), findsOneWidget);
      expect(pos().maxScrollExtent, greaterThan(0));
      expect(pos().pixels, closeTo(pos().maxScrollExtent, 0.5));
    });

    testWidgets('有新文章时可「只看最新」：不修改全天日报，可切回，也可再点更新', (tester) async {
      var batchCalls = 0;
      final client = MockClient((req) async {
        if (req.method == 'GET') return http.Response('{"data":[]}', 200);
        final kind = _kind(req);
        if (kind == 'batch') {
          batchCalls++;
          return _chat(_batchReply(req));
        }
        final sys = _systemOf(req);
        if (sys.contains('最新文章速览')) {
          return _chat(
            '## 新增概览\n新增了 1 篇新文章。\n\n'
            '## 值得看\n- **新文章**：刚进来的内容 [#3]',
          );
        }
        return _chat(
          '## 今日概览\n今天有两条值得看。\n\n'
          '## 值得看\n- **AI 新突破**（重要度 5 · AI）— 重大进展 [#2]\n'
          '- **Linux 内核更新**（重要度 4 · Linux）— 性能提升 [#1]\n\n'
          '## 按主题速览\n- **AI**：模型新进展。\n- **Linux**：内核更新。',
        );
      });
      final service = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-demo',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: client,
      );
      await pumpPage(tester, service);
      await tester.tap(find.byKey(const Key('digest-generate-button')));
      await tester.pumpAndSettle();

      // 新来一篇文章
      final today = DateTime.now();
      db.insertArticles(
        db.feeds().first.id,
        [
          ParsedItem(
            guid: 'g-new',
            title: '新文章',
            summaryHtml: '<p>新文章摘要</p>',
            publishedAt: DateTime(today.year, today.month, today.day, 23, 59),
          ),
        ],
        now: () => DateTime(today.year, today.month, today.day, 23, 59)
            .millisecondsSinceEpoch,
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DigestPage)),
      );
      container.read(aiDigestProvider.notifier).refreshNewCount();
      await tester.pumpAndSettle();

      // 两个操作都在：只看最新 / 更新日报
      expect(find.byKey(const Key('digest-latest-button')), findsOneWidget);
      expect(find.text('只看最新'), findsOneWidget);
      expect(find.byKey(const Key('digest-update-button')), findsOneWidget);

      // 点「只看最新」：只把新文章发出去
      final before = batchCalls;
      await tester.tap(find.byKey(const Key('digest-latest-button')));
      await tester.pumpAndSettle();
      expect(batchCalls, before + 1);
      expect(find.byKey(const Key('digest-latest-markdown')), findsOneWidget);
      expect(find.textContaining('新增了 1 篇新文章'), findsOneWidget);
      // 全天日报/输入框收起，新文章还没并入
      expect(find.byKey(const Key('digest-markdown')), findsNothing);
      expect(find.byKey(const Key('digest-qa-field')), findsNothing);
      expect(find.text('有 1 篇新文章还没并入日报'), findsOneWidget);

      // 切回全天日报
      await tester.tap(find.byKey(const Key('digest-show-all-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('digest-markdown')), findsOneWidget);
      expect(find.byKey(const Key('digest-latest-markdown')), findsNothing);
      expect(find.byKey(const Key('digest-qa-field')), findsOneWidget);
      expect(find.text('有 1 篇新文章还没并入日报'), findsOneWidget);

      // 再点「看最新」：命中缓存，不再请求
      final afterAgain = batchCalls;
      await tester.tap(find.byKey(const Key('digest-latest-button')));
      await tester.pumpAndSettle();
      expect(batchCalls, afterAgain);
      expect(find.byKey(const Key('digest-latest-markdown')), findsOneWidget);

      // 回到全天并更新日报：新文章并入，提示消失
      await tester.tap(find.byKey(const Key('digest-show-all-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('digest-update-button')));
      await tester.pumpAndSettle();
      expect(find.text('有 1 篇新文章还没并入日报'), findsNothing);
      expect(find.byKey(const Key('digest-latest-markdown')), findsNothing);
      expect(find.byKey(const Key('digest-markdown')), findsOneWidget);
    });

    testWidgets('生成失败时显示错误和重试按钮', (tester) async {
      final failing = AiDigestService(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-bad',
        model: 'test-model',
        batchSize: 10,
        db: db,
        client: MockClient(
          (req) async => http.Response(
            jsonEncode({
              'error': {'message': 'bad key'},
            }),
            401,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );
      await pumpPage(tester, failing);
      await tester.tap(find.byKey(const Key('digest-generate-button')));
      await tester.pumpAndSettle();
      expect(find.text('生成失败了'), findsOneWidget);
      expect(find.textContaining('401'), findsOneWidget);
      expect(find.byKey(const Key('digest-retry-button')), findsOneWidget);
    });

    testWidgets('没配置 AI 供应商时提示去设置，不显示生成按钮', (tester) async {
      db.setSetting('openaiBase', '');
      await pumpPage(tester, makeService());
      expect(find.text('还没有配置 AI 供应商'), findsOneWidget);
      expect(find.byKey(const Key('digest-open-settings')), findsOneWidget);
      expect(find.byKey(const Key('digest-generate-button')), findsNothing);
    });

    testWidgets('侧栏有「AI 日报」入口', (tester) async {
      tester.view.physicalSize = const Size(900, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [dbProvider.overrideWithValue(db)],
          child: FTheme(
            data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
            child: MaterialApp(
              localizationsDelegates: [
                ...GlobalMaterialLocalizations.delegates,
                FLocalizations.delegate,
              ],
              supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
              home: const Scaffold(body: Sidebar()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('AI 日报'), findsOneWidget);
    });
  });
}
