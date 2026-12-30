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
  @override
  String get id => 'spy';
  @override
  String get name => 'spy';
  @override
  Future<String> translate(String text, {required String target, String? source}) async => '译:$text';
}

void main() {
  late Db db;
  late int id;
  var fetchCalls = 0;

  setUp(() {
    fetchCalls = 0;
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
  });

  tearDown(() {
    ArticleFetcher.debugFetch = null;
    db.close();
  });

  ReaderController make() => ReaderController(
        db: db,
        service: TranslationService(engine: Spy()),
        article: db.article(id)!,
        targetLang: 'zh-CN',
        initialMode: ReaderMode.original,
        fetchPolicy: FetchPolicy.auto,
      );

  test('自动抓取失败后，再打开不再自动重试', () async {
    ArticleFetcher.debugFetch = (url, {ProxyMode mode = ProxyMode.auto}) async {
      fetchCalls++;
      throw FetchException('站点拒绝了抓取请求（HTTP 403）');
    };

    final c1 = make();
    await c1.load();
    expect(fetchCalls, 1, reason: '第一次会自动抓一次');
    expect(db.article(id)!.fetchFailedAt, isNotNull, reason: '失败要记下来');

    final c2 = make();
    await c2.load();
    expect(fetchCalls, 1, reason: '失败过就别再自动抓了');
    expect(c2.extractError, contains('云朵'), reason: '要告诉用户手动重试');
  });

  test('用户手动抓取成功后会清掉失败标记', () async {
    ArticleFetcher.debugFetch = (url, {ProxyMode mode = ProxyMode.auto}) async {
      fetchCalls++;
      throw FetchException('站点拒绝了抓取请求（HTTP 403）');
    };
    final c1 = make();
    await c1.load();
    expect(db.article(id)!.fetchFailedAt, isNotNull);

    // 换成一个能成功的抓取，用户手动点
    ArticleFetcher.debugFetch = (url, {ProxyMode mode = ProxyMode.auto}) async {
      fetchCalls++;
      return ExtractedArticle(
        title: 'web title',
        blocks: const [
          Block(kind: BlockKind.paragraph, html: '<p>web</p>', text: 'web paragraph one'),
        ],
      );
    };
    await c1.extract();
    expect(c1.webBlocks, isNotEmpty);
    expect(db.article(id)!.fetchFailedAt, isNull, reason: '成功后要清掉标记');
  });
}
