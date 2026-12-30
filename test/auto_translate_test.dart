import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/services/translation.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_controller.dart';
import 'package:sqlite3/sqlite3.dart';

class Spy implements TranslationEngine {
  int calls = 0;
  @override
  String get id => 'spy';
  @override
  String get name => 'spy';
  @override
  Future<String> translate(String text, {required String target, String? source}) async {
    calls++;
    return '译:$text';
  }
}

void main() {
  late Db db;
  late int id;
  late Spy spy;

  void setup({String feedMode = 'auto', String viewMode = 'original'}) {
    db = Db.forTesting(sqlite3.openInMemory());
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.updateFeed(fid, url: 'https://x.com/f', title: 'X', translateMode: feedMode);
    db.insertArticles(fid, [
      ParsedItem(guid: 'g', title: 'English Title', summaryHtml: '<p>${'English body text. ' * 12}</p>')
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    id = db.articles().first.id;
    if (viewMode != 'original') db.setViewMode(id, viewMode);
    spy = Spy();
  }

  ReaderController make() => ReaderController(
        db: db,
        service: TranslationService(engine: spy),
        article: db.article(id)!,
        targetLang: 'zh-CN',
        initialMode: ReaderMode.original,
        fetchPolicy: FetchPolicy.never,
      );

  tearDown(() => db.close());

  test('双语模式：即使没开全局自动翻译也会翻', () async {
    setup(feedMode: 'bilingual');
    final c = make();
    await c.load();
    expect(c.mode, ReaderMode.bilingual);

    await c.autoTranslateIfNeeded(globalAuto: false);
    expect(spy.calls, greaterThan(0));
    expect(db.article(id)!.titleTr, isNotNull);
  });

  test('上次停在仅译文：重新打开也会自动翻', () async {
    setup(viewMode: 'translated');
    final c = make();
    await c.load();
    expect(c.mode, ReaderMode.translated);

    await c.autoTranslateIfNeeded(globalAuto: false);
    expect(spy.calls, greaterThan(0));
  });

  test('原文模式 + 没开自动翻译 → 不翻', () async {
    setup();
    final c = make();
    await c.load();
    await c.autoTranslateIfNeeded(globalAuto: false);
    expect(spy.calls, 0);
  });

  test('原文模式 + 开了自动翻译 → 翻', () async {
    setup();
    final c = make();
    await c.load();
    await c.autoTranslateIfNeeded(globalAuto: true);
    expect(spy.calls, greaterThan(0));
  });

  test('订阅设「不自动翻译」时永远不自动翻', () async {
    setup(feedMode: 'off', viewMode: 'bilingual');
    final c = make();
    await c.load();
    await c.autoTranslateIfNeeded(globalAuto: true);
    expect(spy.calls, 0);
  });

  test('列表已经翻过标题：打开文章仍然要翻正文', () async {
    setup(viewMode: 'translated');
    // 列表翻译先落库的：标题译文 + 显示模式，正文没有
    db.saveTitleTranslation(id, '列表翻的标题');
    final c = make();
    await c.load();
    expect(c.hasTranslation, isFalse, reason: '标题译文不算正文译文');

    await c.autoTranslateIfNeeded(globalAuto: true);
    expect(spy.calls, greaterThan(0), reason: '标题翻过不代表正文翻过');
    expect(c.hasTranslation, isTrue);
  });

  test('已经翻过就不重复翻', () async {
    setup(feedMode: 'bilingual');
    final c = make();
    await c.load();
    await c.autoTranslateIfNeeded(globalAuto: true);
    final first = spy.calls;
    expect(first, greaterThan(0));

    await c.autoTranslateIfNeeded(globalAuto: true);
    expect(spy.calls, first, reason: '不该再打一次接口');
  });
}
