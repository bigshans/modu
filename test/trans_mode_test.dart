import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/services/translation.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_controller.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  ({Db db, ReaderController c}) setup({String? lang, String mode = 'auto'}) {
    final db = Db.forTesting(sqlite3.openInMemory());
    final id = db.addFeed(url: 'https://x.com/feed', title: '源');
    db.insertArticles(id, [
      ParsedItem(
        guid: 'g1',
        title: '标题',
        summaryHtml: '<p>${'这是一段足够长的摘要内容，用来验证翻译模式。' * 10}</p>',
      )
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    db.updateFeed(id,
        url: 'https://x.com/feed', title: '源', translateLang: lang, translateMode: mode);
    final article = db.articles().first;
    final c = ReaderController(
      db: db,
      service: TranslationService(engine: GoogleEngine()),
      article: article,
      targetLang: 'zh-CN',
      initialMode: ReaderMode.original,
      bilingualPreferred: false,
      fetchPolicy: FetchPolicy.never,
    );
    return (db: db, c: c);
  }

  test('订阅设了语言就覆盖全局', () async {
    final t = setup(lang: 'ja');
    await t.c.load();
    expect(t.c.targetLang, 'ja');
    t.db.close();
  });

  test('订阅设「双语对照」→ 打开就是双语', () async {
    final t = setup(mode: 'bilingual');
    await t.c.load();
    expect(t.c.mode, ReaderMode.bilingual);
    expect(t.c.bilingualPreferred, isTrue);
    t.db.close();
  });

  test('订阅设「仅译文」→ 目标语言下没有双语', () async {
    final t = setup(mode: 'translated');
    await t.c.load();
    expect(t.c.mode, ReaderMode.translated);
    expect(t.c.bilingualPreferred, isFalse);
    t.db.close();
  });

  test('订阅设「不自动翻译」→ 关闭自动翻译，初始仍是原文', () async {
    final t = setup(mode: 'off');
    await t.c.load();
    expect(t.c.autoTranslateAllowed, isFalse);
    expect(t.c.mode, ReaderMode.original);
    t.db.close();
  });

  test('跟随全局时初始就是原文，不擅自选双语', () async {
    final t = setup();
    await t.c.load();
    expect(t.c.mode, ReaderMode.original);
    expect(t.c.autoTranslateAllowed, isTrue);
    expect(t.c.bilingualPreferred, isFalse);
    t.db.close();
  });
}

