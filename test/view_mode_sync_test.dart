import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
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

void main() {
  late Db db;
  late int id;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    final f = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(f, [
      ParsedItem(guid: 'g', title: 'Original Title', summaryHtml: '<p>${'Body text here. ' * 10}</p>')
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    id = db.articles().first.id;
  });

  tearDown(() => db.close());

  ReaderController make() => ReaderController(
        db: db,
        service: TranslationService(engine: Spy()),
        article: db.article(id)!,
        targetLang: 'zh-CN',
        initialMode: ReaderMode.original,
        fetchPolicy: FetchPolicy.never,
      );

  test('翻译完成后列表显示译文（模式被持久化）', () async {
    final c = make();
    await c.load();
    expect(db.article(id)!.viewMode, 'original');

    await c.translate();
    final a = db.article(id)!;
    expect(a.viewMode, isNot('original'), reason: '翻完自动切了模式，要落库');
    expect(a.displayTitle, contains('译:Original Title'));
  });

  test('手动切回原文，列表也跟着回原文', () async {
    final c = make();
    await c.load();
    await c.translate();
    expect(db.article(id)!.displayTitle, contains('译:'));

    c.setMode(ReaderMode.original);
    final a = db.article(id)!;
    expect(a.viewMode, 'original');
    expect(a.displayTitle, 'Original Title', reason: '切回原文后列表不能还显示译文');
  });

  test('切模式会通知外层刷新', () async {
    var updates = 0;
    final c = ReaderController(
      db: db,
      service: TranslationService(engine: Spy()),
      article: db.article(id)!,
      targetLang: 'zh-CN',
      initialMode: ReaderMode.original,
      fetchPolicy: FetchPolicy.never,
      onArticleUpdated: (_) => updates++,
    );
    await c.load();
    final before = updates;
    c.setMode(ReaderMode.translated);
    expect(updates, greaterThan(before), reason: '不通知的话列表不会重查');
  });

  test('订阅强制双语时，库里 view_mode 也同步', () async {
    final feed = db.feeds().first;
    db.updateFeed(feed.id, url: feed.url, title: feed.title, translateMode: 'bilingual');

    final c = make();
    await c.load();
    expect(c.mode, ReaderMode.bilingual);
    expect(db.article(id)!.viewMode, 'bilingual', reason: '阅读页和列表必须一致');
  });

  test('重新打开文章时恢复上次的模式', () async {
    final c = make();
    await c.load();
    await c.translate();
    c.setMode(ReaderMode.bilingual);
    expect(db.article(id)!.viewMode, 'bilingual');

    final c2 = make();
    await c2.load();
    expect(c2.mode, ReaderMode.bilingual);
  });
}
