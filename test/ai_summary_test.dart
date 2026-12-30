import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/services/ai_models.dart';
import 'package:modu/services/ai_providers.dart';
import 'package:modu/services/ai_summary.dart';
import 'package:modu/services/translation.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_controller.dart';
import 'package:sqlite3/sqlite3.dart';

class SpyEngine implements TranslationEngine {
  @override
  String get id => 'spy';
  @override
  String get name => 'spy';
  @override
  Future<String> translate(String text, {required String target, String? source}) async =>
      text;
}

class FakeSummarizer extends AiSummarizer {
  FakeSummarizer() : super(baseUrl: 'http://127.0.0.1:1/v1', apiKey: '', model: 'fake-model');

  int calls = 0;

  @override
  Future<String> summarize({
    required String title,
    required String body,
    required String targetLang,
  }) async {
    calls++;
    return 'AI摘要$calls：$title';
  }
}

void main() {
  group('AI 供应商预设', () {
    test('常用供应商齐全且配置有效', () {
      final ids = aiProviders.map((p) => p.id).toSet();
      expect(ids, containsAll(['openai', 'deepseek', 'moonshot', 'qwen', 'zhipu', 'opencodego', 'ollama', 'custom']));
      for (final p in aiProviders) {
        if (p.isCustom) continue;
        expect(p.baseUrl, startsWith('http'));
        expect(p.defaultModel, isNotEmpty);
      }
    });

    test('按接口地址能猜出预设，自定义地址归到 custom', () {
      expect(inferAiProviderId('https://api.deepseek.com/v1/'), 'deepseek');
      expect(inferAiProviderId('https://api.deepseek.com/v1/extra'), 'deepseek');
      expect(inferAiProviderId('http://192.168.1.2:8000/v1'), 'custom');
      expect(inferAiProviderId(''), 'custom');
    });
  });

  group('模型列表获取', () {
    test('从 /models 拉取并去重，附带鉴权和额外请求头', () async {
      http.Request? seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 'deepseek-v4-pro'},
              {'id': 'kimi-k3'},
              {'id': 'deepseek-v4-pro'},
              {'id': ''},
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final models = await fetchAiModels(
        baseUrl: 'https://opencode.ai/inference/go/openai/v1/',
        apiKey: 'sk-go',
        headers: aiExtraHeaders('opencodego', ''),
        client: client,
      );
      expect(models, ['deepseek-v4-pro', 'kimi-k3']);
      expect(seen!.url.toString(), 'https://opencode.ai/inference/go/openai/v1/models');
      expect(seen!.headers['Authorization'], 'Bearer sk-go');
      expect(seen!.headers['x-opencode-session'], 'modu-rss-reader');
    });

    test('接口地址带 /chat/completions 也能纠正到 /models', () async {
      http.Request? seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(jsonEncode({'data': [{'id': 'm1'}]}), 200);
      });
      final models = await fetchAiModels(
        baseUrl: 'http://127.0.0.1:11434/v1/chat/completions',
        client: client,
      );
      expect(models, ['m1']);
      expect(seen!.url.toString(), 'http://127.0.0.1:11434/v1/models');
    });

    test('401 会提示检查 API Key', () async {
      final client = MockClient((req) async => http.Response(
            jsonEncode({'error': {'message': 'invalid key'}}),
            401,
          ));
      expect(
        () => fetchAiModels(baseUrl: 'https://api.openai.com/v1', apiKey: 'bad', client: client),
        throwsA(isA<TranslationException>()
            .having((e) => e.message, 'message', contains('API Key'))),
      );
    });
  });

  group('AI 分类建议', () {
    test('一次解析出「选择已有」和「新建分类」两类建议', () {
      const folders = ['科技', '资讯', '科技资讯'];
      final both = AiFolderSuggester.parseSuggestions(
        'SELECT: 科技\nNEW: 机器学习',
        folders,
      );
      expect(both?.select, '科技');
      expect(both?.newFolder, '机器学习');

      final noneSelect = AiFolderSuggester.parseSuggestions(
        'SELECT: NONE\nNEW: NEW: 机器学习',
        folders,
      );
      expect(noneSelect?.select, isNull);
      expect(noneSelect?.newFolder, '机器学习');

      final json = AiFolderSuggester.parseSuggestions(
        '{"select":"资讯","new":"前端"}',
        folders,
      );
      expect(json?.select, '资讯');
      expect(json?.newFolder, '前端');

      // 新分类名和已有重名时不算新建
      final dup = AiFolderSuggester.parseSuggestions(
        'SELECT: 科技\nNEW: 资讯',
        folders,
      );
      expect(dup?.select, '科技');
      expect(dup?.newFolder, isNull);

      expect(AiFolderSuggester.parseSuggestions('NONE', folders), isNull);
      expect(
        AiFolderSuggester.parseSuggestions('这个内容不太好判断，先不要分类了吧。', folders),
        isNull,
      );
    });

    test('请求要求同时给 SELECT 和 NEW，包含候选文件夹和订阅信息', () async {
      http.Request? seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
          jsonEncode({
            'choices': [
              {'message': {'content': 'SELECT: 科技\nNEW: 机器学习'}},
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final s = AiFolderSuggester(
        baseUrl: 'https://api.deepseek.com/v1',
        apiKey: 'sk-test',
        model: 'deepseek-chat',
        client: client,
      );
      expect(s.configured, isTrue);
      final out = await s.suggestFolders(
        title: '少数派',
        siteUrl: 'https://sspai.com',
        feedUrl: 'https://sspai.com/feed',
        articleTitles: ['一篇科技文章'],
        folders: const ['科技', '资讯'],
      );
      expect(out?.select, '科技');
      expect(out?.newFolder, '机器学习');
      final body = jsonDecode(seen!.body) as Map<String, dynamic>;
      final system = body['messages'][0]['content'] as String;
      final user = body['messages'][1]['content'] as String;
      expect(system, contains('SELECT:'));
      expect(system, contains('NEW:'));
      expect(user, contains('科技'));
      expect(user, contains('资讯'));
      expect(user, contains('少数派'));
      expect(user, contains('一篇科技文章'));
    });
  });

  group('AI 摘要调用', () {
    test('发送系统提示、标题正文和模型，并解析回复', () async {
      http.Request? seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
          jsonEncode({
            'choices': [
              {'message': {'content': '总结内容'}},
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final summarizer = AiSummarizer(
        baseUrl: 'https://api.deepseek.com/v1/',
        apiKey: 'sk-demo',
        model: 'deepseek-chat',
        client: client,
      );
      final out = await summarizer.summarize(
        title: '一篇文章',
        body: '这是正文。',
        targetLang: 'zh-CN',
      );
      expect(out, '总结内容');
      expect(seen!.url.toString(), 'https://api.deepseek.com/v1/chat/completions');
      expect(seen!.headers['Authorization'], 'Bearer sk-demo');
      final body = jsonDecode(seen!.body) as Map<String, dynamic>;
      expect(body['model'], 'deepseek-chat');
      final messages = body['messages'] as List;
      expect(messages[0]['content'], contains('简体中文'));
      expect(messages[1]['content'], contains('一篇文章'));
      expect(messages[1]['content'], contains('这是正文。'));
    });

    test('自定义摘要 prompt 会替换占位符', () async {
      http.Request? seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
          jsonEncode({
            'choices': [
              {'message': {'content': 'ok'}},
            ],
          }),
          200,
        );
      });
      final summarizer = AiSummarizer(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'm',
        summaryPrompt: '请用{lang}总结《{title}》。',
        client: client,
      );
      await summarizer.summarize(
        title: '标题A',
        body: '正文',
        targetLang: 'zh-CN',
      );
      final body = jsonDecode(seen!.body) as Map<String, dynamic>;
      final sys = (body['messages'] as List)[0]['content'] as String;
      expect(sys, '请用简体中文总结《标题A》。');
    });

    test('自定义翻译 prompt 会生效', () async {
      http.Request? seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
          jsonEncode({
            'choices': [
              {'message': {'content': '译文'}},
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final engine = OpenAiCompatEngine(
        baseUrl: 'https://api.example.com/v1',
        apiKey: '',
        model: 'm',
        translatePrompt: 'TRANSLATE INTO {lang} ONLY',
        client: client,
      );
      final out = await engine.translate('hello', target: 'zh-CN');
      expect(out, '译文');
      final body = jsonDecode(seen!.body) as Map<String, dynamic>;
      final sys = (body['messages'] as List)[0]['content'] as String;
      expect(sys, 'TRANSLATE INTO 简体中文 ONLY');
    });

    test('没配置接口地址会给出明确提示', () async {
      final summarizer = AiSummarizer(baseUrl: '', apiKey: '', model: 'x');
      expect(
        () => summarizer.summarize(title: 'T', body: 'B', targetLang: 'zh-CN'),
        throwsA(isA<TranslationException>().having((e) => e.message, 'message', contains('接口地址'))),
      );
    });
  });

  group('阅读页 AI 摘要缓存', () {
    late Db db;
    late int articleId;

    setUp(() {
      db = Db.forTesting(sqlite3.openInMemory());
      final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
      db.insertArticles(fid, [
        ParsedItem(
          guid: 'g',
          title: 'English Title',
          summaryHtml: '<p>${'This is the article body. ' * 10}</p>',
        ),
      ], now: () => DateTime.now().millisecondsSinceEpoch);
      articleId = db.articles().first.id;
    });

    tearDown(() => db.close());

    test('生成后写入缓存，重新打开直接恢复；强制重新生成会再调一次', () async {
      final fake = FakeSummarizer();
      final c = ReaderController(
        db: db,
        service: TranslationService(engine: SpyEngine()),
        article: db.article(articleId)!,
        targetLang: 'zh-CN',
        initialMode: ReaderMode.original,
        fetchPolicy: FetchPolicy.never,
        summarizer: fake,
      );
      await c.load();
      await c.summarize();
      expect(fake.calls, 1);
      expect(c.aiSummary, 'AI摘要1：English Title');
      expect(c.summarizing, isFalse);

      final c2 = ReaderController(
        db: db,
        service: TranslationService(engine: SpyEngine()),
        article: db.article(articleId)!,
        targetLang: 'zh-CN',
        initialMode: ReaderMode.original,
        fetchPolicy: FetchPolicy.never,
        summarizer: fake,
      );
      await c2.load();
      expect(c2.aiSummary, 'AI摘要1：English Title');
      expect(fake.calls, 1, reason: '命中缓存不该重复请求');

      await c2.summarize(force: true);
      expect(fake.calls, 2);
      expect(c2.aiSummary, 'AI摘要2：English Title');
    });

    test('正文太短不生成摘要（自动跳过，手动给提示）', () async {
      final fid = db.feeds().first.id;
      db.insertArticles(fid, [
        ParsedItem(guid: 'short', title: 'Short', summaryHtml: '<p>太短了。</p>'),
      ], now: () => DateTime.now().millisecondsSinceEpoch);
      final a = db.articles().firstWhere((x) => x.guid == 'short');
      final fake = FakeSummarizer();
      final c = ReaderController(
        db: db,
        service: TranslationService(engine: SpyEngine()),
        article: a,
        targetLang: 'zh-CN',
        initialMode: ReaderMode.original,
        fetchPolicy: FetchPolicy.never,
        summarizer: fake,
        summaryMinChars: 200,
      );
      await c.load();
      await c.autoSummarizeIfNeeded(auto: true);
      expect(fake.calls, 0, reason: '正文不足最少字数，自动摘要应跳过');
      await c.summarize();
      expect(fake.calls, 0, reason: '手动也不该为短文生成');
      expect(c.summaryError, contains('少于'));
    });

    test('开了自动摘要会在正文够长时自动生成', () async {
      final fake = FakeSummarizer();
      final c = ReaderController(
        db: db,
        service: TranslationService(engine: SpyEngine()),
        article: db.article(articleId)!,
        targetLang: 'zh-CN',
        initialMode: ReaderMode.original,
        fetchPolicy: FetchPolicy.never,
        summarizer: fake,
        summaryMinChars: 200,
      );
      await c.load();
      await c.autoSummarizeIfNeeded(auto: false);
      expect(fake.calls, 0, reason: '没开自动摘要不生成');
      await c.autoSummarizeIfNeeded(auto: true);
      expect(fake.calls, 1);
      expect(c.aiSummary, 'AI摘要1：English Title');
    });

    test('供应商切换会记住各自选择的模型（含自定义）', () {
      final container = ProviderContainer(
        overrides: [dbProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      final notifier = container.read(settingsProvider.notifier);

      notifier.selectAiProvider('deepseek');
      notifier.update(
        container.read(settingsProvider).copyWith(openaiModel: 'deepseek-reasoner'),
      );
      notifier.selectAiProvider('moonshot');
      expect(container.read(settingsProvider).openaiModel, 'moonshot-v1-8k');
      notifier.update(
        container.read(settingsProvider).copyWith(openaiModel: 'moonshot-v1-32k'),
      );
      notifier.selectAiProvider('deepseek');
      expect(container.read(settingsProvider).openaiModel, 'deepseek-reasoner');
      notifier.selectAiProvider('moonshot');
      expect(container.read(settingsProvider).openaiModel, 'moonshot-v1-32k');

      notifier.selectAiProvider('custom');
      notifier.update(
        container.read(settingsProvider).copyWith(
          openaiBase: 'http://192.168.1.9:8000/v1',
          openaiModel: 'my-local-model',
        ),
      );
      notifier.selectAiProvider('openai');
      notifier.selectAiProvider('custom');
      final back = container.read(settingsProvider);
      expect(back.openaiBase, 'http://192.168.1.9:8000/v1');
      expect(back.openaiModel, 'my-local-model');
    });

    test('供应商切换会记住各自 API Key', () {
      final container = ProviderContainer(
        overrides: [dbProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      final notifier = container.read(settingsProvider.notifier);

      notifier.selectAiProvider('deepseek');
      expect(container.read(settingsProvider).openaiBase, contains('deepseek'));
      notifier.update(container.read(settingsProvider).copyWith(openaiKey: 'sk-ds'));
      notifier.selectAiProvider('moonshot');
      expect(container.read(settingsProvider).openaiKey, isEmpty);
      notifier.selectAiProvider('deepseek');
      expect(container.read(settingsProvider).openaiKey, 'sk-ds');
    });
  });
}
