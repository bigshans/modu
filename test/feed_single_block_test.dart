import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/data/readability.dart';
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

ReaderController make(Db db, TranslationEngine engine) => ReaderController(
      db: db,
      service: TranslationService(engine: engine),
      article: db.articles().first,
      targetLang: 'zh-CN',
      initialMode: ReaderMode.original,
      fetchPolicy: FetchPolicy.never, // 只看订阅内容
    );

void main() {
  test('feed 只给一段纯文本（没有 HTML 标签）也要能读能翻', () async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://www.phoronix.com/rss.php', title: 'Phoronix');
    // Phoronix 的 description 就是这样：一整段纯文本，没有任何标签
    const plain = 'The Linux kernel in-tree Zlib DEFLATE code is used by various '
        'file-systems like Btrfs and F2FS for offering compression, the Crypto API, '
        'crash panic diagnostics compression, and other areas. Yet that code has been '
        'based on Zlib version 1.1.3 for a very long time now.';
    db.insertArticles(feedId, [
      ParsedItem(guid: 'p1', title: 'Linux 7.5 Zlib', url: 'https://www.phoronix.com/news/x', summaryHtml: plain)
    ], now: () => DateTime.now().millisecondsSinceEpoch);

    final spy = Spy();
    final c = make(db, spy);
    await c.load();

    expect(c.blocks, hasLength(1), reason: '单段内容以前会被 >=2 的判断丢掉');
    expect(c.blocks.first.text, contains('Zlib DEFLATE'));
    expect(c.blocks.first.translatable, isTrue);

    await c.translate();
    expect(spy.calls, greaterThan(0));
    expect(c.translations[0], contains('译:'));
    db.close();
  });

  test('太短的内容(不足 80 字)仍然当垃圾丢掉', () async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/f', title: 'x');
    db.insertArticles(feedId, [
      ParsedItem(guid: 'g', title: 't', summaryHtml: '短。')
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final c = make(db, Spy());
    await c.load();
    expect(c.blocks, isEmpty);
    db.close();
  });
  test('只有 enclosure 视频的订阅也能生成视频块', () async {
    const rss = '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/"
     xmlns:content="http://purl.org/rss/1.0/modules/content/">
<channel><title>Video Podcast</title>
<item>
  <title>Video Episode</title>
  <link>https://example.com/v/1</link>
  <guid>v1</guid>
  <description><![CDATA[<p>这一期视频的节目简介文字。</p>]]></description>
  <enclosure url="https://cdn.example.com/v1.mp4" type="video/mp4" length="10"/>
  <media:group>
    <media:content url="https://cdn.example.com/v1.mp4" type="video/mp4" medium="video">
      <media:thumbnail url="https://cdn.example.com/v1.jpg"/>
    </media:content>
  </media:group>
</item>
</channel></rss>''';
    final f = parseFeed(rss, 'https://example.com/feed.xml');
    final item = f.items.single;
    expect(item.contentHtml, contains('<video src="https://cdn.example.com/v1.mp4"'));
    expect(item.contentHtml, contains('poster="https://cdn.example.com/v1.jpg"'));
    expect(item.contentHtml, contains('节目简介文字'));
    expect('<video'.allMatches(item.contentHtml!).length, 1, reason: '同一个视频不要重复两个块');

    final db = Db.forTesting(sqlite3.openInMemory());
    final fid = db.addFeed(url: 'https://example.com/feed.xml', title: 'Video Podcast');
    db.insertArticles(fid, [item], now: () => DateTime.now().millisecondsSinceEpoch);
    final c = make(db, Spy());
    await c.load();
    expect(c.blocks.any((b) => b.kind == BlockKind.video), isTrue);
    expect(c.blocks.map((b) => b.html).join('\n'), contains('cdn.example.com/v1.mp4'));
    db.close();
  });

  test('Atom enclosure 链接也识别成视频块', () {
    const atom = '''
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
<title>Vlog</title>
<entry>
  <title>Episode</title>
  <id>tag:example.com,2026:1</id>
  <link rel="alternate" href="https://example.com/e/1"/>
  <link rel="enclosure" type="video/mp4" href="https://cdn.example.com/e1.mp4"/>
  <summary>一段视频简介文字，长度足够。</summary>
</entry>
</feed>''';
    final f = parseFeed(atom, 'https://example.com/atom.xml');
    final item = f.items.single;
    expect(item.contentHtml, contains('<video src="https://cdn.example.com/e1.mp4"'));
    expect(item.contentHtml, contains('一段视频简介文字'));
  });

  test('老文章重新拉到带视频的 feed 内容时会补写 content_html 并作废旧块', () async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final fid = db.addFeed(url: 'https://feeds.twit.tv/twit_video_hd.xml', title: 'TWiT Video');
    db.insertArticles(fid, [
      ParsedItem(guid: 'ep1', title: 'Episode 1', summaryHtml: '<p>简介文字</p>'),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;
    db.saveBlocks(id, const [
      Block(kind: BlockKind.paragraph, html: '<p>简介文字</p>', text: '简介文字'),
    ], ContentSource.feed);
    db.saveTranslation(id, 0, 'zh-CN', 'h', '译文', source: ContentSource.feed);

    final inserted = db.insertArticles(fid, [
      ParsedItem(
        guid: 'ep1',
        title: 'Episode 1',
        summaryHtml: '<p>简介文字</p>',
        contentHtml: '<p>简介文字</p><video src="https://cdn.example.com/ep1.mp4" controls=""></video>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    expect(inserted, 0);
    final fresh = db.article(id)!;
    expect(fresh.contentHtml, contains('cdn.example.com/ep1.mp4'));
    expect(fresh.feedBlocksJson, isNull, reason: '旧块缓存要作废，重开才会重新切出视频块');
    expect(db.translationsFor(id, 'zh-CN', source: ContentSource.feed), isEmpty);
    db.close();
  });

  test('YouTube 官方频道 RSS 提取简介并转成内嵌 iframe', () {
    const atom = '''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:yt="http://www.youtube.com/xml/schemas/2015"
      xmlns:media="http://search.yahoo.com/mrss/">
<title>Demo Channel</title>
<entry>
  <id>yt:video:abc123XYZ_-</id>
  <yt:videoId>abc123XYZ_-</yt:videoId>
  <title>Demo Video</title>
  <link rel="alternate" href="https://www.youtube.com/watch?v=abc123XYZ_-"/>
  <published>2026-01-01T00:00:00+00:00</published>
  <media:group>
    <media:title>Demo Video</media:title>
    <media:content url="https://www.youtube.com/v/abc123XYZ_-?version=3" type="application/x-shockwave-flash" width="640" height="390"/>
    <media:thumbnail url="https://i2.ytimg.com/vi/abc123XYZ_-/hqdefault.jpg"/>
    <media:description>第一段简介。

第二段简介。</media:description>
  </media:group>
</entry>
</feed>''';
    final f = parseFeed(atom, 'https://www.youtube.com/feeds/videos.xml?channel_id=x');
    final item = f.items.single;
    expect(item.summaryHtml, contains('第一段简介'));
    expect(item.summaryHtml, contains('第二段简介'));
    expect(item.contentHtml, contains('<iframe src="https://www.youtube.com/embed/abc123XYZ_-"'));
    expect(item.contentHtml, contains('第一段简介'));
    final a = extractReadable(item.contentHtml!, url: item.url);
    expect(a.blocks.any((b) => b.kind == BlockKind.video), isTrue);
    expect(a.blocks.map((b) => b.html).join(), contains('youtube.com/embed/abc123XYZ_-'));
  });

}
