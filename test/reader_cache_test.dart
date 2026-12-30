import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/extractor.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/data/readability.dart';
import 'package:modu/services/net.dart';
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
  tearDown(() => ArticleFetcher.debugFetch = null);

  late Db db;
  late int id;
  late Spy spy;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(
        guid: 'a',
        title: 'English Title',
        url: 'https://x.com/a',
        summaryHtml: '<p>short summary only.</p>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    id = db.articles().first.id;
    spy = Spy();
    ArticleFetcher.debugFetch = (url, {ProxyMode mode = ProxyMode.auto}) async => ExtractedArticle(
          title: 'web title',
          blocks: const [
            Block(kind: BlockKind.paragraph, html: '<p>web one</p>', text: 'web paragraph one'),
            Block(kind: BlockKind.paragraph, html: '<p>web two</p>', text: 'web paragraph two'),
          ],
        );
  });

  ReaderController make() => ReaderController(
        db: db,
        service: TranslationService(engine: spy),
        article: db.article(id)!,
        targetLang: 'zh-CN',
        initialMode: ReaderMode.original,
        fetchPolicy: FetchPolicy.auto,
      );

  test('抓网页后翻译过的文章，第二次打开完全命中缓存', () async {
    final c1 = make();
    await c1.load();
    await c1.autoTranslateIfNeeded(globalAuto: true);
    final afterFirst = spy.calls;
    expect(c1.source, ContentSource.web);
    expect(afterFirst, greaterThan(0));
    expect(db.translationsFor(id, 'zh-CN', source: ContentSource.web), isNotEmpty);

    final c2 = make();
    await c2.load();
    expect(c2.hasTranslation, isTrue, reason: '正文译文应该能从库里读到');

    await c2.autoTranslateIfNeeded(globalAuto: true);
    expect(spy.calls, afterFirst, reason: '缓存命中就不该再打接口');
  });

  test('正文已经缓存（不抓网页）时，第二次打开也不再翻译', () async {
    db.saveBlocks(id, const [
      Block(kind: BlockKind.paragraph, html: '<p>a</p>', text: 'feed paragraph alpha'),
      Block(kind: BlockKind.paragraph, html: '<p>b</p>', text: 'feed paragraph beta'),
    ], ContentSource.feed);
    db.setContentSource(id, ContentSource.feed);
    ArticleFetcher.debugFetch = null;

    final c1 = make();
    await c1.load();
    await c1.autoTranslateIfNeeded(globalAuto: true);
    final afterFirst = spy.calls;
    expect(afterFirst, greaterThan(0));

    final c2 = make();
    await c2.load();
    await c2.autoTranslateIfNeeded(globalAuto: true);
    expect(spy.calls, afterFirst);
  });
}
