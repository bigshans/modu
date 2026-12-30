import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/services/list_translation.dart';
import 'package:modu/services/translation.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:modu/ui/reader_controller.dart';
import 'package:modu/ui/article_list.dart';
import 'package:sqlite3/sqlite3.dart';

class FakeEngine implements TranslationEngine {
  final calls = <String>[];

  @override
  String get id => 'fake';

  @override
  String get name => 'fake';

  @override
  Future<String> translate(
    String text, {
    required String target,
    String? source,
  }) async {
    calls.add(text);
    // 保持 \n\n 分段，模拟正常引擎的行为
    return text.split(RegExp(r'\n\s*\n')).map((t) => '译:$t').join('\n\n');
  }
}

void main() {
  late Db db;
  late FakeEngine engine;
  late int feedId;

  ListTranslator make({bool auto = true, bool bilingual = false}) =>
      ListTranslator(
        db: db,
        service: TranslationService(engine: engine),
        settings: TranslationSettings(
          autoTranslate: auto,
          bilingual: bilingual,
        ),
      );

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    engine = FakeEngine();
    feedId = db.addFeed(url: 'https://x.com/f', title: 'X');
  });

  tearDown(() => db.close());

  void addArticle({
    String title = 'English Title',
    String body = 'English body text goes here.',
  }) {
    db.insertArticles(feedId, [
      ParsedItem(guid: 'g', title: title, summaryHtml: '<p>$body</p>'),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
  }

  test('开了自动翻译：新文章标题和摘要都有译文，列表直接显示译文', () async {
    addArticle();
    final id = db.articles().first.id;

    await make().translate([id]);

    final a = db.article(id)!;
    expect(a.titleTr, '译:English Title');
    expect(a.snippetTr, isNotNull);
    expect(a.viewMode, 'translated');
    expect(a.displayTitle, '译:English Title', reason: '列表该显示译文标题');
    expect(engine.calls.length, 2, reason: '标题先单独翻，摘要另起一条');
  });

  test('顺序从新到旧，标题打包一条请求、摘要打包一条请求', () async {
    db.insertArticles(feedId, [
      ParsedItem(
        guid: 'mid',
        title: 'Mid Title',
        summaryHtml: '<p>mid body text is here.</p>',
        publishedAt: DateTime(2024, 1, 2),
      ),
      ParsedItem(
        guid: 'old',
        title: 'Old Title',
        summaryHtml: '<p>old body text is here.</p>',
        publishedAt: DateTime(2024, 1, 1),
      ),
      ParsedItem(
        guid: 'new',
        title: 'New Title',
        summaryHtml: '<p>new body text is here.</p>',
        publishedAt: DateTime(2024, 1, 3),
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    // 故意按「旧 → 新」的顺序传进去，看它自己会不会按时间排
    final ids = db.articles().map((a) => a.id).toList().reversed.toList();

    await make().translate(ids);

    // 同批标题/摘要各自打包成一条请求，顺序仍是新 → 旧，且标题先于摘要
    expect(engine.calls, [
      'New Title\n\nMid Title\n\nOld Title',
      'new body text is here.\n\nmid body text is here.\n\nold body text is here.',
    ]);
  });

  test('标题先翻好先显示，摘要后补', () async {
    addArticle();
    final id = db.articles().first.id;

    final seen = <String>[];
    final translator = ListTranslator(
      db: db,
      service: TranslationService(engine: FakeEngine()),
      settings: const TranslationSettings(autoTranslate: true),
      onTranslated: (a) => seen.add('${a.titleTr}|${a.snippetTr ?? ''}'),
    );
    await translator.translate([id]);

    expect(seen.length, 2, reason: '标题一次回调、摘要再一次');
    expect(seen.first, '译:English Title|', reason: '第一次回调只有标题');
    expect(seen.last, startsWith('译:English Title|译:'), reason: '第二次带上摘要译文');
  });

  test('默认显示双语时，新文章记成双语模式', () async {
    db.updateFeed(
      feedId,
      url: 'https://x.com/f',
      title: 'X',
      translateMode: 'bilingual',
    );
    addArticle();
    final id = db.articles().first.id;

    await make(auto: false).translate([id]);

    expect(db.article(id)!.viewMode, 'bilingual');
    expect(db.article(id)!.titleTr, isNotNull);
  });

  test('没开自动翻译、订阅也没强制：不翻', () async {
    addArticle();
    final id = db.articles().first.id;

    await make(auto: false).translate([id]);

    expect(db.article(id)!.titleTr, isNull);
    expect(db.article(id)!.viewMode, 'original');
    expect(engine.calls, isEmpty);
  });

  test('订阅设了「不自动翻译」：全局开了也跳过', () async {
    db.updateFeed(
      feedId,
      url: 'https://x.com/f',
      title: 'X',
      translateMode: 'off',
    );
    addArticle();
    final id = db.articles().first.id;

    await make().translate([id]);

    expect(db.article(id)!.titleTr, isNull);
    expect(engine.calls, isEmpty);
  });

  test('订阅单独指定了语言：用它而不是全局语言', () async {
    db.updateFeed(
      feedId,
      url: 'https://x.com/f',
      title: 'X',
      translateMode: 'translated',
      translateLang: 'ja',
    );
    addArticle();
    final id = db.articles().first.id;

    final seen = <String>[];
    final translator = ListTranslator(
      db: db,
      service: TranslationService(engine: _TargetSpy(seen)),
      settings: const TranslationSettings(autoTranslate: false),
    );
    await translator.translate([id]);

    expect(seen, isNotEmpty);
    expect(seen.every((t) => t == 'ja'), isTrue);
  });

  test('标题已经是目标语言：不翻', () async {
    addArticle(title: '这是一篇中文文章', body: '这是一段中文摘要内容，够长了。');
    final id = db.articles().first.id;

    await make().translate([id]);

    expect(db.article(id)!.titleTr, isNull);
    expect(engine.calls, isEmpty);
  });
  group('翻译规则', policyTests);

  group('优先级：正文翻译 > 列表翻译', () {
    test('列表翻译只填空，不会盖掉正文已经翻好的译文', () {
      addArticle();
      final id = db.articles().first.id;
      db.saveTitleTranslation(id, '正文标题译文');
      db.saveSnippetTranslation(id, '正文摘要译文');

      expect(db.saveTitleTranslationIfEmpty(id, '列表标题译文'), isFalse);
      expect(db.saveSnippetTranslationIfEmpty(id, '列表摘要译文'), isFalse);
      expect(db.article(id)!.titleTr, '正文标题译文');
      expect(db.article(id)!.snippetTr, '正文摘要译文');
    });

    test('正文后到也能覆盖列表翻译（无条件写入）', () {
      addArticle();
      final id = db.articles().first.id;
      expect(db.saveTitleTranslationIfEmpty(id, '列表标题译文'), isTrue);
      db.saveTitleTranslation(id, '正文标题译文');
      expect(db.article(id)!.titleTr, '正文标题译文');
    });

    test('列表先翻、正文后翻：最终以正文的摘要译文为准', () async {
      db.insertArticles(feedId, [
        ParsedItem(
          guid: 'race',
          title: 'English Title',
          summaryHtml: '<p>Summary text from the feed only.</p>',
          contentHtml: '<p>${'Content body text from the feed. ' * 8}</p>',
        ),
      ], now: () => DateTime.now().millisecondsSinceEpoch);
      final id = db.articles().first.id;

      await make().translate([id]);
      expect(db.article(id)!.snippetTr, contains('Summary text from the feed'));

      final c = ReaderController(
        db: db,
        service: TranslationService(engine: engine),
        article: db.article(id)!,
        targetLang: 'zh-CN',
        initialMode: ReaderMode.original,
        fetchPolicy: FetchPolicy.never,
      );
      await c.load();
      await c.translate();

      final after = db.article(id)!;
      expect(
        after.snippetTr,
        contains('Content body text from the feed'),
        reason: '正文译文优先级更高',
      );
    });
  });

  testWidgets('只翻屏幕上真正看得见的那几篇，不一次翻完积压', (tester) async {
    db.setSetting('autoTranslate', '1');
    // 30 篇英文老文章：屏幕一屏放不下
    db.insertArticles(feedId, [
      for (var i = 0; i < 30; i++)
        ParsedItem(
          guid: 'g$i',
          title: 'English Title Number $i',
          summaryHtml: '<p>English body text number $i goes here.</p>',
        ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dbProvider.overrideWithValue(db),
          translationServiceProvider.overrideWithValue(
            TranslationService(engine: engine),
          ),
        ],
        child: FTheme(
          data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
          child: MaterialApp(
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              FLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            home: Scaffold(body: ArticleList(selectedId: null, onOpen: (_) {})),
          ),
        ),
      ),
    );
    await tester.pump(); // 列表建好，可见项上报
    // 攒批 + 翻译（各篇之间有间隔）
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    final translated = db
        .articles()
        .where((a) => (a.titleTr ?? '').isNotEmpty)
        .length;
    expect(translated, greaterThan(0), reason: '看得见的那些要翻');
    expect(translated, lessThan(30), reason: '屏幕外的老文章不该被顺手翻掉');
    expect(translated, lessThanOrEqualTo(10), reason: '一屏也就这么多');
  });

  testWidgets('往下滚到哪翻到哪：预构建但没露出来的行滚进视野后也要翻', (tester) async {
    db.setSetting('autoTranslate', '1');
    db.insertArticles(feedId, [
      for (var i = 0; i < 30; i++)
        ParsedItem(
          guid: 'g$i',
          title: 'English Title Number $i',
          summaryHtml: '<p>English body text number $i goes here.</p>',
        ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dbProvider.overrideWithValue(db),
          translationServiceProvider.overrideWithValue(
            TranslationService(engine: engine),
          ),
        ],
        child: FTheme(
          data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
          child: MaterialApp(
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              FLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            home: Scaffold(body: ArticleList(selectedId: null, onOpen: (_) {})),
          ),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    final before = db
        .articles()
        .where((a) => (a.titleTr ?? '').isNotEmpty)
        .length;
    expect(before, greaterThan(0));

    // 往下滑一批（预构建的行这时才真正露出来）
    await tester.drag(find.byType(ListView), const Offset(0, -1500));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    final after = db
        .articles()
        .where((a) => (a.titleTr ?? '').isNotEmpty)
        .length;
    expect(after, greaterThan(before), reason: '滚进视野的文章也要补翻');
    expect(after, lessThan(30), reason: '没滚到的还是不要翻');
  });

  test('没开自动翻译：一篇都不翻', () async {
    addArticle();
    final id = db.articles().first.id;

    final container = ProviderContainer(
      overrides: [
        dbProvider.overrideWithValue(db),
        translationServiceProvider.overrideWithValue(
          TranslationService(engine: engine),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(articlesProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(db.article(id)!.titleTr, isNull);
    expect(engine.calls, isEmpty);
  });

  test('并发调用共享去重集合：同一篇文章只翻一次', () async {
    addArticle();
    final id = db.articles().first.id;
    final shared = <int>{};
    int translated = 0;
    final slow = _SlowEngine(translated: () => translated++);
    final a = ListTranslator(
      db: db,
      service: TranslationService(engine: slow),
      settings: const TranslationSettings(autoTranslate: true),
      inFlight: shared,
    );
    final b = ListTranslator(
      db: db,
      service: TranslationService(engine: slow),
      settings: const TranslationSettings(autoTranslate: true),
      inFlight: shared,
    );
    await Future.wait([
      a.translate([id]),
      b.translate([id]),
    ]);
    // 两条并发调用里只有一条真正去翻（另一条被去重集合拦掉）
    expect(slow.batches, 2, reason: '只翻一篇：标题一条 + 摘要一条');
    expect(db.article(id)!.titleTr, '译:English Title');
  });
}

class _SlowEngine implements TranslationEngine {
  _SlowEngine({required this.translated});
  final void Function() translated;
  int batches = 0;

  @override
  String get id => 'slow';

  @override
  String get name => 'slow';

  @override
  Future<String> translate(
    String text, {
    required String target,
    String? source,
  }) async {
    batches++;
    translated();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return text.split(RegExp(r'\n\s*\n')).map((t) => '译:$t').join('\n\n');
  }
}

class _TargetSpy implements TranslationEngine {
  _TargetSpy(this.seen);
  final List<String> seen;

  @override
  String get id => 'spy';

  @override
  String get name => 'spy';

  @override
  Future<String> translate(
    String text, {
    required String target,
    String? source,
  }) async {
    seen.add(target);
    return '译:$text';
  }
}

void policyTests() {
  const global = TranslationSettings(autoTranslate: true, bilingual: true);

  TranslationPolicy p(
    String? mode, {
    String? lang,
    TranslationSettings s = global,
  }) => resolveTranslationPolicy(feedMode: mode, feedLang: lang, settings: s);

  test('订阅设了不翻译：全局怎么设都不翻', () {
    expect(p('off').enabled, isFalse);
    expect(
      p('off', s: const TranslationSettings(autoTranslate: true)).enabled,
      isFalse,
    );
  });

  test('订阅指定了模式：不看全局自动翻译开关', () {
    const off = TranslationSettings(autoTranslate: false);
    expect(p('translated', s: off).enabled, isTrue);
    expect(p('translated', s: off).displayMode, 'translated');
    expect(p('bilingual', s: off).enabled, isTrue);
    expect(p('bilingual', s: off).displayMode, 'bilingual');
  });

  test('订阅跟随全局（auto / 没设置）：完全听全局', () {
    const on = TranslationSettings(autoTranslate: true, bilingual: false);
    const off = TranslationSettings(autoTranslate: false);
    expect(p('auto', s: on).enabled, isTrue);
    expect(p('auto', s: on).displayMode, 'translated');
    expect(p(null, s: on).enabled, isTrue, reason: '没设置过 = 跟随全局');
    expect(p('auto', s: off).enabled, isFalse);
    expect(p(null, s: off).enabled, isFalse);
  });

  test('全局默认双语：跟随全局的订阅显示成双语', () {
    expect(p('auto', s: global).displayMode, 'bilingual');
  });

  test('订阅单独指定语言：优先于全局语言', () {
    expect(p('auto', lang: 'ja').lang, 'ja');
    expect(p('auto').lang, 'zh-CN');
    expect(p('auto', lang: '').lang, 'zh-CN', reason: '空串当没设置');
  });
}
