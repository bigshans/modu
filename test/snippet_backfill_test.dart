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
  test('老缓存（有正文但没有 snippet）启动时自动补算', () {
    final raw = sqlite3.openInMemory();
    final db = Db.forTesting(raw);
    final feedId = db.addFeed(url: 'https://x.com/feed', title: '源');
    db.insertArticles(feedId, [
      ParsedItem(guid: 'g1', title: 't', summaryHtml: '<p>RSS 摘要和正文完全不一样</p>')
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;

    // 模拟老版本：正文写进去了，但没有 snippet 列的内容
    db.saveBlocks(id, const [
      Block(kind: BlockKind.paragraph, html: '<p>x</p>', text: '正文真正的第一段，应该成为列表摘要'),
    ], ContentSource.web);
    raw.execute('UPDATE articles SET snippet = NULL WHERE id = ?', [id]);
    expect(db.article(id)!.snippet, isNull);

    // 重新打开数据库（模拟重启）→ 回填
    final db2 = Db.forTesting(raw);
    expect(db2.article(id)!.snippet, contains('正文真正的第一段'));
    db2.close();
  });

  test('打开文章时正文已缓存，也会补上摘要', () async {
    final raw = sqlite3.openInMemory();
    final db = Db.forTesting(raw);
    final feedId = db.addFeed(url: 'https://x.com/feed', title: '源');
    db.insertArticles(feedId, [
      ParsedItem(guid: 'g2', title: 't', summaryHtml: '<p>RSS 摘要</p>')
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;
    db.saveBlocks(id, const [
      Block(kind: BlockKind.paragraph, html: '<p>x</p>', text: '缓存的正文段落，长度足够当摘要用'),
    ], ContentSource.feed);
    raw.execute('UPDATE articles SET snippet = NULL WHERE id = ?', [id]);

    final c = ReaderController(
      db: db,
      service: TranslationService(engine: Spy()),
      article: db.article(id)!,
      targetLang: 'zh-CN',
      initialMode: ReaderMode.original,
      fetchPolicy: FetchPolicy.never,
    );
    await c.load();
    expect(db.article(id)!.snippet, contains('缓存的正文段落'));
    db.close();
  });
}
