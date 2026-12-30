import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  Db newDb() {
    final db = Db.forTesting(sqlite3.openInMemory());
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(
        guid: 'a',
        title: 'Alpha Article',
        summaryHtml: '<p>summary oldalpha body</p>',
      ),
    ], now: () => 1000);
    return db;
  }

  test('按标题和摘要能搜到', () {
    final db = newDb();
    expect(db.articles(query: 'Alpha').map((a) => a.title), ['Alpha Article']);
    expect(db.articles(query: 'oldalpha'), hasLength(1));
    expect(db.articles(query: 'nosuchword'), isEmpty);
  });

  test('保存正文后，原来搜不到的正文词能搜到（索引会更新）', () {
    final db = newDb();
    expect(db.articles(query: 'needle'), isEmpty);
    final id = db.articles().first.id;
    db.saveBlocks(id, [
      const Block(
        kind: BlockKind.paragraph,
        html: '<p>haystack with needle inside</p>',
        text: 'haystack with needle inside',
      ),
    ], ContentSource.web);
    expect(db.articles(query: 'needle').map((a) => a.id), [id]);
    // 再次保存新正文，旧索引项要能被替换掉
    db.saveBlocks(id, [
      const Block(
        kind: BlockKind.paragraph,
        html: '<p>replaced by anchor only</p>',
        text: 'replaced by anchor only',
      ),
    ], ContentSource.web);
    expect(db.articles(query: 'anchor').map((a) => a.id), [id]);
    expect(db.articles(query: 'needle'), isEmpty);
  });

  test('合并同步文章补上摘要后索引也跟着更新', () {
    final db = Db.forTesting(sqlite3.openInMemory());
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(guid: 'a', title: 'Alpha Article'),
    ], now: () => 1000);
    final id = db.articles().first.id;
    expect(db.articles(query: 'freshword'), isEmpty);
    final merged = db.mergeSyncedArticle(
      fid,
      guid: 'a',
      title: 'Alpha Article',
      summaryHtml: '<p>freshword summary</p>',
      withRead: true,
    );
    expect(merged, 2);
    expect(db.articles(query: 'freshword').map((a) => a.id), [id]);
  });

  test('删订阅时索引里对应文章一起清掉', () {
    final db = newDb();
    final fid = db.feeds().first.id;
    expect(db.articles(query: 'Alpha'), hasLength(1));
    db.deleteFeed(fid);
    expect(db.articles(query: 'Alpha'), isEmpty);
  });

  test('老的 contentless 索引表会迁移并重建', () {
    // 模拟安装过的老库：索引表没有 contentless_delete=1
    final raw = sqlite3.openInMemory();
    raw.execute('''
      CREATE VIRTUAL TABLE articles_fts
      USING fts5(title, body, content='', tokenize='unicode61 remove_diacritics 2');
    ''');
    final db = Db.forTesting(raw);
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(guid: 'g', title: 'Migration Test', summaryHtml: '<p>tokenbody</p>'),
    ], now: () => 1000);
    expect(db.articles(query: 'Migration'), hasLength(1));
    final id = db.articles().first.id;
    db.saveBlocks(id, [
      const Block(kind: BlockKind.paragraph, html: '<p>updated text</p>', text: 'updated text'),
    ], ContentSource.web);
    expect(db.articles(query: 'updated').map((a) => a.id), [id]);
  });
}
