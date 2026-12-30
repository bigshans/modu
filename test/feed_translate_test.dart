import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/services/translation.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_controller.dart';
import 'package:sqlite3/sqlite3.dart';

class FakeEngine implements TranslationEngine {
  int calls = 0;
  @override
  String get id => 'fake';
  @override
  String get name => '假引擎';
  @override
  Future<String> translate(String text, {required String target, String? source}) async {
    calls++;
    return '【译】$text';
  }
}

void main() {
  test('订阅自带正文（feadBlocks）也能翻译', () async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/feed', title: '源');
    final content = '<p>${'This is a full English paragraph from the feed. ' * 12}</p>'
        '<p>${'Second paragraph, also from the feed content. ' * 12}</p>';
    db.insertArticles(feedId, [
      ParsedItem(
        guid: 'g1',
        title: 'Feed article',
        url: 'https://x.com/a',
        summaryHtml: content,
        contentHtml: content,
      )
    ], now: () => DateTime.now().millisecondsSinceEpoch);

    final article = db.articles().first;
    final engine = FakeEngine();
    final c = ReaderController(
      db: db,
      service: TranslationService(engine: engine),
      article: article,
      targetLang: 'zh-CN',
      initialMode: ReaderMode.original,
      fetchPolicy: FetchPolicy.never, // 只用订阅内容，不联网
    );
    await c.load();

    // ignore: avoid_print
    print('来源=${c.source} 块数=${c.blocks.length} 可翻译=${c.blocks.where((b) => b.translatable).length}');
    expect(c.blocks, isNotEmpty);
    expect(c.fromFeed, isTrue);

    await c.translate();
    // ignore: avoid_print
    print('引擎调用=${engine.calls} 译文=${c.translations.length} 错误=${c.translateError}');
    expect(engine.calls, greaterThan(0));
    expect(c.translations.keys.where((k) => k >= 0), isNotEmpty);
    db.close();
  });

  test('切到网页版后译文不串到订阅版', () async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/feed', title: '源');
    db.insertArticles(feedId, [
      ParsedItem(guid: 'g2', title: 't', contentHtml: '<p>${'feed text here. ' * 40}</p>')
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final article = db.articles().first;

    // 手工塞两套不同的块，模拟 feed 版和网页版
    db.saveBlocks(article.id, const [
      Block(kind: BlockKind.paragraph, html: '<p>feed one</p>', text: 'feed one'),
    ], ContentSource.feed);
    db.saveBlocks(article.id, const [
      Block(kind: BlockKind.paragraph, html: '<p>web one</p>', text: 'web one'),
    ], ContentSource.web);
    db.saveTranslation(article.id, 0, 'zh-CN', 'h', '订阅译文', source: ContentSource.feed);
    db.saveTranslation(article.id, 0, 'zh-CN', 'h', '网页译文', source: ContentSource.web);

    final c = ReaderController(
      db: db,
      service: TranslationService(engine: FakeEngine()),
      article: db.article(article.id)!,
      targetLang: 'zh-CN',
      initialMode: ReaderMode.original,
      fetchPolicy: FetchPolicy.never,
    );
    await c.load();
    expect(c.translations[0], anyOf('订阅译文', '网页译文'));

    await c.switchSource(c.source == ContentSource.feed ? ContentSource.web : ContentSource.feed);
    final expected = c.source == ContentSource.feed ? '订阅译文' : '网页译文';
    expect(c.translations[0], expected, reason: '切换来源后译文要跟着换');
    db.close();
  });

  test('只存过网页版块的文章也能切回订阅版', () async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/feed2', title: '源');
    db.insertArticles(feedId, [
      ParsedItem(
        guid: 'g3',
        title: 't',
        contentHtml: '<p>subscribed summary text.</p>',
      )
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final article = db.articles().first;

    // 模拟：订阅只给了一小段摘要，后来手动抓了网页版并落库
    db.saveBlocks(article.id, const [
      Block(kind: BlockKind.paragraph, html: '<p>web full</p>', text: '网页正文'),
    ], ContentSource.web);

    final c = ReaderController(
      db: db,
      service: TranslationService(engine: FakeEngine()),
      article: db.article(article.id)!,
      targetLang: 'zh-CN',
      initialMode: ReaderMode.original,
      fetchPolicy: FetchPolicy.never,
    );
    await c.load();
    expect(c.source, ContentSource.web);
    expect(c.canSwitchSource, isTrue, reason: '网页版文章也要能切回订阅内容');

    await c.switchSource(ContentSource.feed);
    expect(c.source, ContentSource.feed);
    expect(c.blocks.map((b) => b.text), contains('subscribed summary text.'));
    db.close();
  });

  test('清掉抓取的网页后回到订阅版，库里网页块也删了', () async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/feed3', title: '源');
    db.insertArticles(feedId, [
      ParsedItem(guid: 'g4', title: 't', contentHtml: '<p>${'feed body. ' * 30}</p>')
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final article = db.articles().first;
    db.saveBlocks(article.id, const [
      Block(kind: BlockKind.paragraph, html: '<p>feed</p>', text: '订阅正文'),
    ], ContentSource.feed);
    db.saveBlocks(article.id, const [
      Block(kind: BlockKind.paragraph, html: '<p>web</p>', text: '网页正文'),
    ], ContentSource.web);
    db.setContentSource(article.id, ContentSource.web);

    final c = ReaderController(
      db: db,
      service: TranslationService(engine: FakeEngine()),
      article: db.article(article.id)!,
      targetLang: 'zh-CN',
      initialMode: ReaderMode.original,
      fetchPolicy: FetchPolicy.never,
    );
    await c.load();
    expect(c.source, ContentSource.web);
    expect(c.webBlocks, isNotEmpty);

    c.clearWeb();
    expect(c.source, ContentSource.feed);
    expect(c.webBlocks, isEmpty);
    expect(c.blocks.map((b) => b.text), contains('订阅正文'));
    final stored = db.article(article.id)!;
    expect(stored.hasWebBlocks, isFalse);
    expect(stored.contentSource, ContentSource.feed);
    db.close();
  });
}
