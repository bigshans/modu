import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/services/translation.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_controller.dart';
import 'package:sqlite3/sqlite3.dart';

class Spy implements TranslationEngine {
  @override
  String get id => 'spy';
  @override
  String get name => 'spy';
  @override
  Future<String> translate(String text, {required String target, String? source}) async =>
      '译:$text';
}

ReaderController make(Db db, Article article) => ReaderController(
      db: db,
      service: TranslationService(engine: Spy()),
      article: article,
      targetLang: 'zh-CN',
      initialMode: ReaderMode.original,
      fetchPolicy: FetchPolicy.never,
    );

void main() {
  late Db db;
  late int articleId;

  setUp(() async {
    db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/feed', title: '源');
    db.insertArticles(feedId, [
      ParsedItem(
        guid: 'g1',
        title: 'Linux 7.5 Zlib Update',
        url: 'https://x.com/a',
        summaryHtml: '<p>${'The kernel Zlib code is ancient and needs an update. ' * 6}</p>'
            '<p>${'Second paragraph with more details about the change. ' * 4}</p>',
      )
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    articleId = db.articles().first.id;
  });

  tearDown(() => db.close());

  test('翻译后标题译文落库，列表能读到', () async {
    final c = make(db, db.article(articleId)!);
    await c.load();
    await c.translate();

    final fresh = db.article(articleId)!;
    expect(fresh.titleTr, isNotNull);
    expect(fresh.titleTr, contains('译:Linux 7.5 Zlib Update'));
    expect(fresh.displayTitle, fresh.titleTr, reason: '列表应显示译文');
  });

  test('列表摘要跟着正文第一段走，并带译文', () async {
    final c = make(db, db.article(articleId)!);
    await c.load();
    await c.translate();

    final fresh = db.article(articleId)!;
    expect(fresh.snippet, contains('kernel Zlib code is ancient'));
    expect(fresh.snippetTr, isNotNull);
    expect(fresh.snippetTr, contains('译:'));
  });

  test('没有译文时列表退回原始标题和 RSS 摘要', () async {
    final a = db.article(articleId)!;
    expect(a.titleTr, isNull);
    expect(a.displayTitle, a.title);

    // load 之后正文摘要才会写入
    final c = make(db, a);
    await c.load();
    expect(db.article(articleId)!.snippet, isNotNull);
  });

  test('库里只有 title_tr 时，阅读页也能显示标题译文', () async {
    db.saveTitleTranslation(articleId, '只有库里有译文');
    final c = make(db, db.article(articleId)!);
    await c.load();
    expect(c.translations[-1], '只有库里有译文');
  });

  test('清掉译文时标题/摘要译文一起清', () async {
    final c = make(db, db.article(articleId)!);
    await c.load();
    await c.translate();
    expect(db.article(articleId)!.titleTr, isNotNull);

    db.clearTranslations(articleId, 'zh-CN');
    final after = db.article(articleId)!;
    expect(after.titleTr, isNull);
    expect(after.snippetTr, isNull);
  });
}
