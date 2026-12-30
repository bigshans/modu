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

void main() {
  late Db db;
  late int id;
  late int updates;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/feed', title: '源');
    db.insertArticles(feedId, [
      ParsedItem(guid: 'g1', title: 'Article', summaryHtml: '<p>placeholder text for the feed</p>')
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    id = db.articles().first.id;

    // 两套内容明显不同，方便断言
    db.saveBlocks(id, const [
      Block(kind: BlockKind.paragraph, html: '<p>feed version</p>', text: 'feed version text here'),
    ], ContentSource.feed);
    db.saveBlocks(id, const [
      Block(kind: BlockKind.paragraph, html: '<p>web version</p>', text: 'web version text here'),
    ], ContentSource.web);
    updates = 0;
  });

  tearDown(() => db.close());

  ReaderController make() => ReaderController(
        db: db,
        service: TranslationService(engine: Spy()),
        article: db.article(id)!,
        targetLang: 'zh-CN',
        initialMode: ReaderMode.original,
        fetchPolicy: FetchPolicy.never,
        onArticleUpdated: (_) => updates++,
      );

  test('切换来源会通知外层刷新（列表才能跟着变）', () async {
    final c = make();
    await c.load();
    final before = updates;
    await c.switchSource(c.source == ContentSource.web ? ContentSource.feed : ContentSource.web);
    expect(updates, greaterThan(before), reason: '切换来源必须回调，否则列表不刷新');
  });

  test('切换来源后库里摘要变成另一套正文的第一段', () async {
    final c = make();
    await c.load();
    final first = db.article(id)!.snippet;
    await c.switchSource(c.source == ContentSource.web ? ContentSource.feed : ContentSource.web);
    final second = db.article(id)!.snippet;
    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(first, isNot(second), reason: '两套正文不一样，摘要必须跟着换');
  });

  test('摘要译文跟着来源切换，不会串到另一套', () async {
    final c = make();
    await c.load();
    await c.switchSource(ContentSource.feed);
    await c.translate();
    final tr1 = db.article(id)!.snippetTr;
    expect(tr1, contains('feed version'));

    await c.switchSource(ContentSource.web);
    final tr2 = db.article(id)!.snippetTr;
    expect(tr2 ?? '', isNot(contains('feed version')), reason: '网页版没翻过，不能顶着订阅版的译文');
  });
}
