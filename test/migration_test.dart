import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:sqlite3/sqlite3.dart';

/// 老的 v1 库结构（加托盘那一版的形态）
const _v1Schema = '''
CREATE TABLE feeds (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  url TEXT NOT NULL UNIQUE, title TEXT NOT NULL, site_url TEXT, icon_url TEXT,
  folder TEXT, added_at INTEGER NOT NULL, last_fetched_at INTEGER, last_error TEXT
);
CREATE TABLE articles (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  feed_id INTEGER NOT NULL REFERENCES feeds(id) ON DELETE CASCADE,
  guid TEXT NOT NULL, url TEXT, title TEXT NOT NULL, author TEXT,
  published_at INTEGER, summary_html TEXT, content_html TEXT, blocks_json TEXT,
  word_count INTEGER NOT NULL DEFAULT 0, fetched_at INTEGER,
  read INTEGER NOT NULL DEFAULT 0, starred INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL, UNIQUE(feed_id, guid)
);
CREATE TABLE translations (
  article_id INTEGER NOT NULL, block_idx INTEGER NOT NULL, lang TEXT NOT NULL,
  src_hash TEXT NOT NULL, text TEXT NOT NULL,
  PRIMARY KEY (article_id, block_idx, lang)
);
CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
PRAGMA user_version = 1;
''';

void main() {
  test('v1 库能升到当前版本，旧正文缓存会被作废', () {
    final raw = sqlite3.openInMemory();
    raw.execute(_v1Schema);
    final now = DateTime.now().millisecondsSinceEpoch;
    raw.execute(
      'INSERT INTO feeds(url,title,added_at) VALUES(?,?,?)',
      ['https://x.com/feed', '测试源', now],
    );
    raw.execute(
      'INSERT INTO articles(feed_id,guid,title,blocks_json,created_at) VALUES(1,?,?,?,?)',
      [
        'g1',
        '旧文章',
        Block.encodeList(const [
          Block(kind: BlockKind.paragraph, html: '<p>老缓存</p>', text: '老缓存'),
        ]),
        now,
      ],
    );
    raw.execute(
      "INSERT INTO translations(article_id,block_idx,lang,src_hash,text) VALUES(1,0,'zh-CN','h','旧译文')",
    );

    final db = Db.forTesting(raw);

    // 新列都在，且旧流程没炸
    final cols = raw.select('PRAGMA table_info(articles)').map((r) => r['name']).toSet();
    expect(cols, containsAll(['feed_blocks_json', 'web_blocks_json', 'content_source']));
    final feedCols = raw.select('PRAGMA table_info(feeds)').map((r) => r['name']).toSet();
    expect(feedCols, contains('sort_order'), reason: '订阅可以手动排序');
    expect(cols, contains('fetch_failed_at'), reason: '失败的自动抓取要记一笔');
    expect(feedCols, contains('rsshub_base'), reason: 'RSSHub 订阅要记住自己的实例');
    final folderCols = raw.select('PRAGMA table_info(folders)').map((r) => r['name']).toSet();
    expect(folderCols, contains('sort_order'), reason: '文件夹可以手动排序');
    final tables = raw
        .select("SELECT name FROM sqlite_master WHERE type = 'table'")
        .map((r) => r['name'])
        .toSet();
    expect(tables, contains('cache'), reason: '大块缓存不塞进 settings');
    expect(feedCols, contains('updated_at'), reason: '双向同步要按修改时间合并');
    expect(raw.select("PRAGMA user_version").first.values.first, 16);
    final indexes = raw
        .select("SELECT name FROM sqlite_master WHERE type = 'index'")
        .map((r) => r['name'])
        .toSet();
    expect(indexes, contains('idx_articles_sort'), reason: '列表排序要有表达式索引');

    // 版本变了：正文与译文缓存都清空，等下次打开重切
    final a = db.article(1)!;
    expect(a.hasFeedBlocks, isFalse);
    expect(a.hasWebBlocks, isFalse);
    expect(db.translationsFor(1, 'zh-CN'), isEmpty);

    // 基础查询仍然正常
    expect(db.feeds(), hasLength(1));
    expect(db.articles(), hasLength(1));
  });

  test('同一版本再启动不会反复清缓存', () {
    final raw = sqlite3.openInMemory();
    raw.execute(_v1Schema);
    final db = Db.forTesting(raw); // 第一次：迁移 + 作废
    final now = DateTime.now().millisecondsSinceEpoch;
    final feedId = db.addFeed(url: 'https://x.com/f', title: 'f');
    final articleId = db.insertArticles(
      feedId,
      [ParsedItem(guid: 'g2', title: 't', summaryHtml: '<p>x</p>')],
      now: () => now,
    );
    expect(articleId, 1);
    final id = db.articles().first.id;
    db.saveBlocks(
      id,
      const [Block(kind: BlockKind.paragraph, html: '<p>新内容</p>', text: '新内容')],
      ContentSource.feed,
    );

    // 模拟再次启动：版本没变，缓存要留着
    final db2 = Db.forTesting(raw);
    expect(db2.article(id)!.hasFeedBlocks, isTrue);
  });
}
