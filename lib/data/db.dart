import 'dart:async';
import 'dart:convert';


import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../services/diag.dart';
import '../services/rsshub.dart';
import 'feed_parser.dart';
import 'models.dart';

/// 轻量 DAO。项目规模不值得上 drift + build_runner，
/// 手写 SQL 反而更容易看清查询计划（列表页只有 3 条关键查询）。
class Db {
  Db._(this._db);

  /// 测试用：直接注入一个内存库，绕开 path_provider
  factory Db.forTesting(Database db) {
    final instance = Db._(db);
    instance._setup();
    return instance;
  }

  final Database _db;
  static Db? _inst;
  static Db get instance => _inst!;

  /// 正文提取逻辑的版本。改了 readability 的行为就 +1，
  /// 旧的块缓存会全部作废重切（否则修好的 bug 在老文章上不生效）。
  static const contentVersion = 5;

  static Future<Db> init() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return openAt(p.join(dir.path, 'rss_reader.db'));
  }

  /// 按固定路径打开。后台隔离（WorkManager）里不依赖 path_provider，
  /// 直接把主隔离算出来的路径塞进来就能开同一个库。
  static Db openAt(String file) {
    final raw = sqlite3.open(file);
    final db = Db._(raw).._filePath = file;
    db._setup();
    _inst = db;
    return db;
  }

  String? _filePath;

  /// 库文件路径（内存库/测试为 null）
  String? get filePath => _filePath;

  void _setup() {
    _db.execute('PRAGMA journal_mode = WAL;');
    _db.execute('PRAGMA foreign_keys = ON;');
    _db.execute('PRAGMA synchronous = NORMAL;');
    // 主隔离和后台隔离是两个连接，撞上写锁时等一下，别直接抛 SQLITE_BUSY
    _db.execute('PRAGMA busy_timeout = 5000;');

    final version = _db.select('PRAGMA user_version;').first.values.first as int;

    if (version < 1) {
      _db.execute('''
        CREATE TABLE IF NOT EXISTS feeds (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          url TEXT NOT NULL UNIQUE,
          title TEXT NOT NULL,
          site_url TEXT,
          icon_url TEXT,
          folder TEXT,
          proxy_mode TEXT,
          fetch_policy TEXT,
          refresh_interval INTEGER,
          translate_lang TEXT,
          translate_mode TEXT,
          added_at INTEGER NOT NULL,
          last_fetched_at INTEGER,
          last_error TEXT
        );
        CREATE TABLE IF NOT EXISTS articles (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          feed_id INTEGER NOT NULL REFERENCES feeds(id) ON DELETE CASCADE,
          guid TEXT NOT NULL,
          url TEXT,
          title TEXT NOT NULL,
          author TEXT,
          published_at INTEGER,
          summary_html TEXT,
          content_html TEXT,
          feed_blocks_json TEXT,
          web_blocks_json TEXT,
          content_source TEXT,
          view_mode TEXT,
          title_tr TEXT,
          snippet TEXT,
          snippet_tr TEXT,
          word_count INTEGER NOT NULL DEFAULT 0,
          fetched_at INTEGER,
          read INTEGER NOT NULL DEFAULT 0,
          starred INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL,
          UNIQUE(feed_id, guid)
        );
        CREATE INDEX IF NOT EXISTS idx_articles_pub ON articles(published_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS idx_articles_feed ON articles(feed_id, published_at DESC);
        CREATE TABLE IF NOT EXISTS translations (
          article_id INTEGER NOT NULL,
          block_idx INTEGER NOT NULL,
          lang TEXT NOT NULL,
          source TEXT NOT NULL DEFAULT 'web',
          src_hash TEXT NOT NULL,
          text TEXT NOT NULL,
          PRIMARY KEY (article_id, block_idx, lang, source)
        );
        CREATE TABLE IF NOT EXISTS settings (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS folders (
          name TEXT PRIMARY KEY,
          created_at INTEGER NOT NULL
        );
        PRAGMA user_version = 9;
      ''');
    } else {
      if (version < 2) {
        // v1 的库：正文只有一份 blocks_json，且都是网页抓的
        _db.execute('ALTER TABLE articles ADD COLUMN feed_blocks_json TEXT;');
        _db.execute('ALTER TABLE articles ADD COLUMN web_blocks_json TEXT;');
        _db.execute('ALTER TABLE articles ADD COLUMN content_source TEXT;');
        _db.execute(
          "UPDATE articles SET web_blocks_json = blocks_json, "
          "content_source = 'web' WHERE blocks_json IS NOT NULL AND blocks_json <> ''",
        );
        _db.execute('PRAGMA user_version = 2;');
      }
      if (version < 3) {
        // 译文缓存要区分正文来源，否则同一下标的 feed 版和网页版会互相污染
        final hasOld = _db
            .select("SELECT name FROM sqlite_master WHERE type='table' AND name='translations'")
            .isNotEmpty;
        _db.execute('''
          CREATE TABLE IF NOT EXISTS translations_new (
            article_id INTEGER NOT NULL,
            block_idx INTEGER NOT NULL,
            lang TEXT NOT NULL,
            source TEXT NOT NULL DEFAULT 'web',
            src_hash TEXT NOT NULL,
            text TEXT NOT NULL,
            PRIMARY KEY (article_id, block_idx, lang, source)
          );
        ''');
        if (hasOld) {
          _db.execute(
            'INSERT OR IGNORE INTO translations_new(article_id, block_idx, lang, source, src_hash, text) '
            "SELECT article_id, block_idx, lang, 'web', src_hash, text FROM translations",
          );
          _db.execute('DROP TABLE translations');
        }
        _db.execute('ALTER TABLE translations_new RENAME TO translations');
        _db.execute('PRAGMA user_version = 3;');
      }
    if (version < 4) {
      // 每个订阅可以单独指定代理策略和正文抓取策略
      _db.execute('ALTER TABLE feeds ADD COLUMN proxy_mode TEXT;');
      _db.execute('ALTER TABLE feeds ADD COLUMN fetch_policy TEXT;');
      _db.execute('PRAGMA user_version = 4;');
    }

    if (version < 5) {
      // 每个订阅可以单独设置更新间隔（分钟，NULL = 跟随全局）
      _db.execute('ALTER TABLE feeds ADD COLUMN refresh_interval INTEGER;');
      _db.execute('PRAGMA user_version = 5;');
    }

    if (version < 6) {
      // 每个订阅可以单独指定翻译语言和显示方式
      _db.execute('ALTER TABLE feeds ADD COLUMN translate_lang TEXT;');
      _db.execute('ALTER TABLE feeds ADD COLUMN translate_mode TEXT;');
      _db.execute('PRAGMA user_version = 6;');
    }

    if (version < 7) {
      // 标题译文 + 列表摘要（跟着正文明细走，让列表和阅读页保持一致）
      _db.execute('ALTER TABLE articles ADD COLUMN title_tr TEXT;');
      _db.execute('ALTER TABLE articles ADD COLUMN snippet TEXT;');
      _db.execute('ALTER TABLE articles ADD COLUMN snippet_tr TEXT;');
      _db.execute('PRAGMA user_version = 7;');
    }

    if (version < 8) {
      // 每篇文章记住当前显示模式，列表据此决定要不要显示译文
      _db.execute('ALTER TABLE articles ADD COLUMN view_mode TEXT;');
      _db.execute('PRAGMA user_version = 8;');
    }

    if (version < 9) {
      // 文件夹独立成表：以前靠 feeds.folder 去重，空文件夹根本不存在
      _db.execute('''
        CREATE TABLE IF NOT EXISTS folders (
          name TEXT PRIMARY KEY,
          created_at INTEGER NOT NULL
        );
        INSERT OR IGNORE INTO folders(name, created_at)
          SELECT DISTINCT folder, 0 FROM feeds WHERE folder IS NOT NULL AND folder <> '';
        PRAGMA user_version = 9;
      ''');
    }

    }

    if (version < 10) {
      // 订阅可以手动排序：排序值只管组内先后
      _db.execute('ALTER TABLE feeds ADD COLUMN sort_order INTEGER;');
      final rows = _db.select(
        'SELECT id FROM feeds ORDER BY folder IS NOT NULL, folder COLLATE NOCASE, title COLLATE NOCASE',
      );
      var i = 0;
      for (final r in rows) {
        _db.execute('UPDATE feeds SET sort_order = ? WHERE id = ?', [i++, r['id']]);
      }
      _db.execute('PRAGMA user_version = 10;');
    }

    if (version < 11) {
      // 自动抓正文失败过就记一笔，下次打开不再自动重试，等用户自己点
      _db.execute('ALTER TABLE articles ADD COLUMN fetch_failed_at INTEGER;');
      _db.execute('PRAGMA user_version = 11;');
    }

    if (version < 12) {
      // RSSHub 订阅记住自己用的实例，换实例时只改 base、不动路由
      _db.execute('ALTER TABLE feeds ADD COLUMN rsshub_base TEXT;');
      _db.execute('PRAGMA user_version = 12;');
    }

    if (version < 13) {
      // 大块缓存（比如 RSSHub 的站点规则，几百 KB）不进 settings 表：
      // 启动时 allSettings() 会把整表读一遍，塞进去纯属给自己找事
      _db.execute('''
        CREATE TABLE IF NOT EXISTS cache (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        );
        PRAGMA user_version = 13;
      ''');
    }

    if (version < 14) {
      // 订阅内容（标题/文件夹/地址）的修改时间：局域网双向同步靠它做 last-write-wins
      _db.execute('ALTER TABLE feeds ADD COLUMN updated_at INTEGER;');
      _db.execute('UPDATE feeds SET updated_at = added_at WHERE updated_at IS NULL;');
      _db.execute('PRAGMA user_version = 14;');
    }

    if (version < 15) {
      // 文件夹也能手动排序：现有文件夹沿用原来的名称顺序
      _db.execute('ALTER TABLE folders ADD COLUMN sort_order INTEGER;');
      final rows = _db.select('SELECT name FROM folders ORDER BY name COLLATE NOCASE');
      var i = 0;
      for (final r in rows) {
        _db.execute('UPDATE folders SET sort_order = ? WHERE name = ?', [i++, r['name']]);
      }
      _db.execute('PRAGMA user_version = 15;');
    }

    if (version < 16) {
      // 列表默认排序是 COALESCE(published_at, created_at) DESC，普通的
      // published_at 索引吃不上，建个表达式索引免掉每次全表临时排序
      _db.execute(
        'CREATE INDEX IF NOT EXISTS idx_articles_sort '
        'ON articles(COALESCE(published_at, created_at) DESC, id DESC)',
      );
      _db.execute('PRAGMA user_version = 16;');
    }


    _invalidateStaleContent();
    _backfillSnippets();
    _setupFts();
  }

  /// 全文索引。必须用 `contentless_delete=1`：不带它的话 SQLite 不允许对
  /// contentless FTS5 表 DELETE，文章正文更新时索引会永远停在入库那一刻。
  /// 老版本的索引建表语句里没有这个选项，检测到就整表重建。
  /// FTS5 不一定编进系统 sqlite，任何失败都退回 LIKE 搜索，不阻断启动。
  void _setupFts() {
    _ftsReady = false;
    try {
      final existing = _db.select(
        "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'articles_fts'",
      );
      final schema = existing.isEmpty ? '' : (existing.first['sql'] as String? ?? '');
      final stale = schema.isNotEmpty && !schema.contains('contentless_delete');
      final pending = setting('ftsRebuild') == '1';
      if (stale || pending) {
        _db.execute('BEGIN');
        try {
          _db.execute('DROP TABLE IF EXISTS articles_fts');
          _db.execute('''
            CREATE VIRTUAL TABLE articles_fts
            USING fts5(title, body, content='', contentless_delete=1,
                       tokenize='unicode61 remove_diacritics 2');
          ''');
          _reindexAllFts();
          setSetting('ftsRebuild', '0');
          _db.execute('COMMIT');
        } catch (_) {
          _db.execute('ROLLBACK');
          rethrow;
        }
      } else {
        _db.execute('''
          CREATE VIRTUAL TABLE IF NOT EXISTS articles_fts
          USING fts5(title, body, content='', contentless_delete=1,
                     tokenize='unicode61 remove_diacritics 2');
        ''');
      }
      _ftsReady = true;
    } catch (e) {
      _ftsReady = false;
      unawaited(Diag.log('[db] FTS 不可用，搜索退回 LIKE：$e'));
    }
  }

  /// 把现有文章全部灌进 FTS（重建索引 / 迁移用）。
  void _reindexAllFts() {
    final rows = _db.select(
      'SELECT id, title, summary_html, feed_blocks_json, web_blocks_json, content_source '
      'FROM articles',
    );
    for (final r in rows) {
      _db.execute('INSERT INTO articles_fts(rowid, title, body) VALUES(?,?,?)', [
        r['id'] as int,
        ((r['title'] as String?) ?? ''),
        _searchBodyOf(r),
      ]);
    }
  }

  /// 一篇文章进搜索索引的纯文本：优先用已缓存的正文块，没有就退回摘要。
  /// 标题和正文都和列表/阅读页看到的一致。
  static String _searchBodyOf(Map<String, Object?> r) {
    final web = r['web_blocks_json'] as String?;
    final feed = r['feed_blocks_json'] as String?;
    final source = (r['content_source'] as String?) == 'feed' ? feed : web;
    final blocks = Block.decodeList(source ?? web ?? feed);
    if (blocks.isNotEmpty) {
      final text = blocks.map((b) => b.text).join('\n').trim();
      if (text.isNotEmpty) return _plain(text);
    }
    return _plain((r['summary_html'] as String?) ?? '');
  }

  /// 提取器升级后清掉旧缓存（译文按块下标存的，一起作废）
  void _invalidateStaleContent() {
    final cached = setting('contentVersion');
    if (cached == '$contentVersion') return;
    _db.execute('UPDATE articles SET feed_blocks_json = NULL, web_blocks_json = NULL');
    _db.execute('DELETE FROM translations');
    setSetting('contentVersion', '$contentVersion');
  }

  /// 老版本的正文缓存里没有 snippet，列表只能退回 RSS summary，
  /// 于是「列表」和「阅读页」显示的不是同一份内容。这里补算一次。
  /// 每次启动只处理还没补上的，处理过的不再重复。
  void _backfillSnippets() {
    // 每批 500 条扫到没有为止；算不出摘要的写空串占位，
    // 否则它们永远是 NULL，每次启动都重复扫到、超过 500 条后的文章永远补不上
    while (true) {
      final rows = _db.select(
        'SELECT id, feed_blocks_json, web_blocks_json, content_source FROM articles '
        'WHERE snippet IS NULL AND (feed_blocks_json IS NOT NULL OR web_blocks_json IS NOT NULL) '
        'LIMIT 500',
      );
      if (rows.isEmpty) break;
      transaction(() {
        for (final r in rows) {
          final web = r['web_blocks_json'] as String?;
          final feed = r['feed_blocks_json'] as String?;
          final source = (r['content_source'] as String?) == 'feed' ? feed : web;
          final blocks = Block.decodeList(source ?? web ?? feed);
          final snippet = blocks.isEmpty ? '' : _snippetOf(blocks);
          _db.execute('UPDATE articles SET snippet = ? WHERE id = ?', [snippet, r['id']]);
        }
      });
      if (rows.length < 500) break;
    }
  }

  bool _ftsReady = false;

  // ---------------------------------------------------------------- feeds

  List<Feed> feeds() => _db
      .select('''
        SELECT f.*,
          (SELECT COUNT(*) FROM articles a WHERE a.feed_id = f.id AND a.read = 0) AS unread,
          (SELECT COUNT(*) FROM articles a WHERE a.feed_id = f.id) AS total
        FROM feeds f
        ORDER BY COALESCE(f.sort_order, 1 << 30), f.folder IS NOT NULL,
                 f.folder COLLATE NOCASE, f.title COLLATE NOCASE
      ''')
      .map(Feed.fromRow)
      .toList(growable: false);

  Feed? feed(int id) {
    final rs = _db.select('''
      SELECT f.*,
        (SELECT COUNT(*) FROM articles a WHERE a.feed_id = f.id AND a.read = 0) AS unread,
        (SELECT COUNT(*) FROM articles a WHERE a.feed_id = f.id) AS total
      FROM feeds f WHERE f.id = ?''', [id]);
    return rs.isEmpty ? null : Feed.fromRow(rs.first);
  }

  Feed? feedByUrl(String url) {
    final rs = _db.select('SELECT * FROM feeds WHERE url = ?', [url]);
    return rs.isEmpty ? null : Feed.fromRow(rs.first);
  }

  int addFeed({
    required String url,
    required String title,
    String? siteUrl,
    String? iconUrl,
    String? folder,
    String? rsshubBase,
    int? updatedAt,
    String proxyMode = 'auto',
    String fetchPolicy = 'auto',
    int? refreshInterval,
    String? translateLang,
    String translateMode = 'auto',
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute(
      'INSERT INTO feeds(url, title, site_url, icon_url, folder, rsshub_base, added_at, '
      'updated_at, sort_order, proxy_mode, fetch_policy, refresh_interval, '
      'translate_lang, translate_mode) '
      'VALUES(?,?,?,?,?,?,?,?, (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM feeds), ?,?,?,?,?)',
      [
        url,
        title,
        siteUrl,
        iconUrl,
        folder,
        rsshubBase,
        now,
        updatedAt ?? now,
        proxyMode,
        fetchPolicy,
        refreshInterval,
        translateLang,
        translateMode,
      ],
    );
    return _db.lastInsertRowId;
  }

  /// 同步来的修改：标题/文件夹/站点地址 + 修改时间，一并对齐到对方的状态
  void applyRemoteFeed(
    int id, {
    required String title,
    required String? folder,
    String? siteUrl,
    required int updatedAt,
  }) {
    final f = folder?.trim();
    if (f != null && f.isNotEmpty) createFolder(f);
    _db.execute(
      'UPDATE feeds SET title = ?, folder = ?, site_url = COALESCE(?, site_url), '
      'updated_at = ? WHERE id = ?',
      [title, (f == null || f.isEmpty) ? null : f, siteUrl, updatedAt, id],
    );
  }

  void updateFeedFetch(int id, {String? title, String? siteUrl, String? iconUrl, String? error}) {
    _db.execute(
      '''UPDATE feeds SET last_fetched_at = ?,
           title = COALESCE(?, title),
           site_url = COALESCE(?, site_url),
           icon_url = COALESCE(?, icon_url),
           last_error = ?
         WHERE id = ?''',
      [DateTime.now().millisecondsSinceEpoch, title, siteUrl, iconUrl, error, id],
    );
  }

  /// 所有文件夹（包括里面一个订阅都没有的），按手动顺序排；
  /// 没排过的（比如老库里只在 feeds 里出现的）排在后面，按名称兜底。
  List<String> folderNames() => _db
      .select('''
        SELECT a.name FROM (
          SELECT name FROM folders
          UNION
          SELECT DISTINCT folder AS name FROM feeds
            WHERE folder IS NOT NULL AND folder <> ''
        ) a
        LEFT JOIN folders f ON f.name = a.name
        ORDER BY COALESCE(f.sort_order, 1 << 30), a.name COLLATE NOCASE''')
      .map((r) => r['name'] as String)
      .toList(growable: false);

  /// 建一个空文件夹（不挂订阅也能存在）
  void createFolder(String name) {
    final n = name.trim();
    if (n.isEmpty) return;
    // 新文件夹放到最后，已有次序不动
    _db.execute(
      'INSERT OR IGNORE INTO folders(name, created_at, sort_order) '
      'VALUES(?,?, (SELECT COALESCE(MAX(sort_order), -1) + 1 FROM folders))',
      [n, DateTime.now().millisecondsSinceEpoch],
    );
  }

  /// 按传入顺序重排文件夹
  void reorderFolders(List<String> names) {
    if (names.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute('BEGIN IMMEDIATE');
    try {
      for (var i = 0; i < names.length; i++) {
        final n = names[i];
        _db.execute(
          'INSERT OR IGNORE INTO folders(name, created_at) VALUES(?,?)',
          [n, now],
        );
        _db.execute('UPDATE folders SET sort_order = ? WHERE name = ?', [i, n]);
      }
      _db.execute('COMMIT');
    } catch (e) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // ------------------------------------------------------------- 缓存占用

  /// 库里各类占用（粗略按字段长度算，够判断量级）
  CacheUsage cacheUsage() {
    int scalar(String sql) {
      final rows = _db.select(sql);
      if (rows.isEmpty) return 0;
      final v = rows.first.values.first;
      return v is int ? v : int.tryParse('$v') ?? 0;
    }

    final pageCount = scalar('PRAGMA page_count');
    final pageSize = scalar('PRAGMA page_size');
    return CacheUsage(
      database: pageCount * pageSize,
      content: scalar('''SELECT COALESCE(SUM(
            LENGTH(COALESCE(feed_blocks_json, '')) +
            LENGTH(COALESCE(web_blocks_json, '')) +
            LENGTH(COALESCE(content_html, '')) +
            LENGTH(COALESCE(summary_html, '')) +
            LENGTH(COALESCE(snippet, ''))), 0) FROM articles'''),
      translations: scalar('''SELECT COALESCE(SUM(LENGTH(text)), 0) FROM translations''') +
          scalar('''SELECT COALESCE(SUM(
            LENGTH(COALESCE(title_tr, '')) +
            LENGTH(COALESCE(snippet_tr, ''))), 0) FROM articles'''),
      articles: scalar('SELECT COUNT(*) FROM articles'),
    );
  }

  /// 清掉已读文章的正文缓存：下次打开会重新抓取/切块
  int clearReadArticleContent() {
    _db.execute('''
      UPDATE articles
      SET feed_blocks_json = NULL, web_blocks_json = NULL, snippet = NULL
      WHERE read = 1''');
    final n = _db.updatedRows;
    _db.execute('VACUUM');
    return n;
  }

  /// 清掉已读文章的译文（正文段落 + 列表标题/摘要）
  int clearReadArticleTranslations() {
    _db.execute(
      'DELETE FROM translations WHERE article_id IN (SELECT id FROM articles WHERE read = 1)',
    );
    final n = _db.updatedRows;
    _db.execute(
      'UPDATE articles SET title_tr = NULL, snippet_tr = NULL WHERE read = 1',
    );
    _db.execute('VACUUM');
    return n;
  }

  /// 按传入顺序重排订阅。只影响同一组内的先后，跨组的数值冲突无所谓。
  void reorderFeeds(List<int> ids) {
    if (ids.isEmpty) return;
    _db.execute('BEGIN IMMEDIATE');
    try {
      for (var i = 0; i < ids.length; i++) {
        _db.execute('UPDATE feeds SET sort_order = ? WHERE id = ?', [i, ids[i]]);
      }
      _db.execute('COMMIT');
    } catch (e) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void setFeedFolder(int feedId, String? folder) {
    final n = folder?.trim();
    if (n != null && n.isNotEmpty) createFolder(n);
    _db.execute(
      'UPDATE feeds SET folder = ?, updated_at = ? WHERE id = ?',
      [n == null || n.isEmpty ? null : n, DateTime.now().millisecondsSinceEpoch, feedId],
    );
  }

  void renameFolder(String from, String to) {
    final n = to.trim();
    if (n.isEmpty || from == n) return;
    final targetExists = _db
        .select('SELECT 1 FROM folders WHERE name = ?', [n])
        .isNotEmpty;
    // 改名保留原来的排序位置；目标名已存在时才删掉被并进去的那一行
    if (targetExists) {
      _db.execute('DELETE FROM folders WHERE name = ?', [from]);
    } else {
      _db.execute('UPDATE folders SET name = ? WHERE name = ?', [n, from]);
    }
    createFolder(n);
    _db.execute('UPDATE feeds SET folder = ? WHERE folder = ?', [n, from]);
  }

  /// 删文件夹不删订阅，订阅回到「未分类」
  void deleteFolder(String name) {
    _db.execute('DELETE FROM folders WHERE name = ?', [name]);
    _db.execute('UPDATE feeds SET folder = NULL WHERE folder = ?', [name]);
  }

  /// `updateFeed` 里 rsshubBase 的「没传」标记：老调用方（测试、重命名之外的
  /// 局部更新）不该顺手把 RSSHub 类型抹掉。
  static const _keepRssHub = Object();

  /// 编辑订阅：名称 / 地址 / 文件夹。改地址时不动已有文章。
  /// 返回 null 表示成功，否则返回给用户看的错误原因。
  String? updateFeed(
    int id, {
    required String url,
    required String title,
    String? folder,
    String? proxyMode,
    String? fetchPolicy,
    int? refreshInterval,
    String? translateLang,
    String? translateMode,
    Object? rsshubBase = _keepRssHub,
  }) {
    final trimmedUrl = url.trim();
    final trimmedTitle = title.trim();
    if (trimmedTitle.isEmpty) return '名称不能为空';
    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return '地址无效';

    final other = feedByUrl(trimmedUrl);
    if (other != null && other.id != id) return '这个地址已经被「${other.title}」占用了';

    final setRssHub = !identical(rsshubBase, _keepRssHub);
    _db.execute(
      'UPDATE feeds SET url = ?, title = ?, folder = ?, proxy_mode = ?, fetch_policy = ?, '
      'refresh_interval = ?, translate_lang = ?, translate_mode = ?'
      '${setRssHub ? ', rsshub_base = ?' : ''}'
      ', updated_at = ? WHERE id = ?',
      [
        trimmedUrl,
        trimmedTitle,
        (folder == null || folder.trim().isEmpty) ? null : folder.trim(),
        proxyMode,
        fetchPolicy,
        refreshInterval,
        translateLang,
        translateMode,
        if (setRssHub) rsshubBase as String?,
        DateTime.now().millisecondsSinceEpoch,
        id,
      ],
    );
    return null;
  }

  /// 升级之前订的 RSSHub 地址还不知道自己是 RSSHub（`rsshub_base` 为空）。
  /// 按实例列表把它们认领回来，以后换实例、自动换路才能顾得上。返回认领数。
  int adoptRssHubInstances(List<String> instances) {
    var adopted = 0;
    for (final f in feeds()) {
      if (f.rsshubBase != null) continue;
      final base = RssHub.matchBase(f.url, instances);
      if (base == null) continue;
      if (RssHub.routeOfFeedUrl(f.url, base) == '/') continue;
      _db.execute('UPDATE feeds SET rsshub_base = ? WHERE id = ?', [base, f.id]);
      adopted++;
    }
    return adopted;
  }

  /// RSSHub 订阅换实例：路由不动，只换 base。
  /// 文章链接如果也指着旧实例（RSSHub 自己生成的页面），一并改掉——
  /// 否则订阅换了、点开老文章还是死链。返回挪动的订阅数。
  int repointRssHubInstances(String newBase) {
    final base = RssHub.normalize(newBase);
    if (base == null) return 0;
    final rows = _db.select(
      'SELECT id, url, rsshub_base FROM feeds WHERE rsshub_base IS NOT NULL',
    );
    var moved = 0;
    for (final r in rows) {
      final id = r['id'] as int;
      final oldUrl = r['url'] as String;
      final oldBase = (r['rsshub_base'] as String?) ?? base;
      final route = RssHub.routeOfFeedUrl(oldUrl, oldBase);
      final url = RssHub.join(base, route);
      if (url == oldUrl && oldBase == base) continue;
      try {
        _db.execute(
          'UPDATE feeds SET url = ?, rsshub_base = ?, updated_at = ? WHERE id = ?',
          [url, base, DateTime.now().millisecondsSinceEpoch, id],
        );
      } on SqliteException {
        // 换过去跟别的订阅撞地址了：这个留着让用户手动改，别连带整个迁移失败
        continue;
      }
      if (oldBase != base) _rewriteArticleUrls(id, oldBase, base);
      moved++;
    }
    return moved;
  }

  /// 刷新时发现当前实例不通、换到别的实例成功了，记下新地址
  void updateFeedRssHubBase(int id, {required String url, required String base}) {
    _db.execute(
      'UPDATE feeds SET url = ?, rsshub_base = ?, updated_at = ? WHERE id = ?',
      [url, base, DateTime.now().millisecondsSinceEpoch, id],
    );
  }

  /// 把指向旧实例的文章链接前缀换成新实例。用 substr 比对，避免 LIKE 的
  /// `%` `_` 转义问题。
  void _rewriteArticleUrls(int feedId, String fromBase, String toBase) {
    final from = RssHub.stripSlash(fromBase);
    final to = RssHub.stripSlash(toBase);
    if (from.isEmpty || from == to) return;
    _db.execute(
      'UPDATE articles SET url = ? || substr(url, ?) '
      'WHERE feed_id = ? AND substr(url, 1, ?) = ?',
      [to, from.length + 1, feedId, from.length, from],
    );
  }

  void renameFeed(int id, String title) => _db.execute(
    'UPDATE feeds SET title = ?, updated_at = ? WHERE id = ?',
    [title, DateTime.now().millisecondsSinceEpoch, id],
  );

  void deleteFeed(int id) {
    if (_ftsReady) {
      try {
        _db.execute(
          'DELETE FROM articles_fts WHERE rowid IN '
          '(SELECT id FROM articles WHERE feed_id = ?)',
          [id],
        );
      } catch (e) {
        _ftsReady = false;
        unawaited(Diag.log('[db] 清理 FTS 索引失败，搜索退回 LIKE：$e'));
      }
    }
    _db.execute('DELETE FROM feeds WHERE id = ?', [id]);
  }

  // ------------------------------------------------------------- articles

  int _txDepth = 0;

  /// 把一批写操作包进同一个事务：要么全成，要么全滚。
  /// 事务里逐条语句各自提交的话，几百篇同步要几秒，中途失败还会留半截状态。
  T transaction<T>(T Function() body) {
    if (_txDepth > 0) return body();
    _txDepth++;
    _db.execute('BEGIN IMMEDIATE');
    try {
      final result = body();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    } finally {
      _txDepth--;
    }
  }

  /// 列表筛选条件统一在这里拼，保证 count 与 select 用同一套 where。
  ///
  /// [dateFrom] / [dateTo] 是毫秒时间戳，左闭右开 [dateFrom, dateTo)，
  /// 按文章发布时间（没有发布时间时退回入库时间，与列表排序口径一致）过滤。
  ({List<String> where, List<Object?> args}) _filters({
    int? feedId,
    String? folder,
    bool starredOnly = false,
    bool unreadOnly = false,
    String query = '',
    int? dateFrom,
    int? dateTo,
  }) {
    final where = <String>[];
    final args = <Object?>[];

    if (starredOnly) where.add('a.starred = 1');
    if (unreadOnly) where.add('a.read = 0');
    if (feedId != null) {
      where.add('a.feed_id = ?');
      args.add(feedId);
    }
    if (folder != null && folder.isNotEmpty) {
      where.add('a.feed_id IN (SELECT id FROM feeds WHERE folder = ?)');
      args.add(folder);
    }
    if (dateFrom != null) {
      where.add('COALESCE(a.published_at, a.created_at) >= ?');
      args.add(dateFrom);
    }
    if (dateTo != null) {
      where.add('COALESCE(a.published_at, a.created_at) < ?');
      args.add(dateTo);
    }

    final q = query.trim();
    if (q.isNotEmpty) {
      final ftsIds = _ftsReady ? _ftsSearch(q, limit: 2000) : null;
      if (ftsIds != null) {
        if (ftsIds.isEmpty) {
          where.add('0');
        } else {
          where.add('a.id IN (${ftsIds.join(',')})');
        }
      } else {
        where.add('(a.title LIKE ? OR a.summary_html LIKE ?)');
        args.addAll(['%$q%', '%$q%']);
      }
    }
    return (where: where, args: args);
  }

  /// 分页取文章。列表是懒加载的，一次只取一页，避免大库一次性读进内存。
  List<Article> articles({
    int? feedId,
    String? folder,
    bool starredOnly = false,
    bool unreadOnly = false,
    String query = '',
    int? dateFrom,
    int? dateTo,
    int limit = 60,
    int offset = 0,
  }) {
    final f = _filters(
      feedId: feedId,
      folder: folder,
      starredOnly: starredOnly,
      unreadOnly: unreadOnly,
      query: query,
      dateFrom: dateFrom,
      dateTo: dateTo,
    );
    final sql = '''
      SELECT a.*, f.title AS feed_title, f.translate_mode AS feed_translate_mode
      FROM articles a JOIN feeds f ON f.id = a.feed_id
      ${f.where.isEmpty ? '' : 'WHERE ${f.where.join(' AND ')}'}
      ORDER BY COALESCE(a.published_at, a.created_at) DESC, a.id DESC
      LIMIT ? OFFSET ?''';
    return _db
        .select(sql, [...f.args, limit, offset])
        .map(Article.fromRow)
        .toList(growable: false);
  }

  /// 列表页一次拿到「当前页 + 总数」：筛选条件（尤其 FTS 搜索）只算一遍，
  /// 综合列表不再把同一次搜索跑两遍。
  ({List<Article> items, int total}) articlesPage({
    int? feedId,
    String? folder,
    bool starredOnly = false,
    bool unreadOnly = false,
    String query = '',
    int? dateFrom,
    int? dateTo,
    int limit = 60,
    int offset = 0,
  }) {
    final f = _filters(
      feedId: feedId,
      folder: folder,
      starredOnly: starredOnly,
      unreadOnly: unreadOnly,
      query: query,
      dateFrom: dateFrom,
      dateTo: dateTo,
    );
    final whereSql = f.where.isEmpty ? '' : 'WHERE ${f.where.join(' AND ')}';
    final items = _db
        .select(
          '''
      SELECT a.*, f.title AS feed_title, f.translate_mode AS feed_translate_mode
      FROM articles a JOIN feeds f ON f.id = a.feed_id
      $whereSql
      ORDER BY COALESCE(a.published_at, a.created_at) DESC, a.id DESC
      LIMIT ? OFFSET ?''',
          [...f.args, limit, offset],
        )
        .map(Article.fromRow)
        .toList(growable: false);
    final total = _db
        .select('SELECT COUNT(*) AS c FROM articles a $whereSql', f.args)
        .first['c'] as int;
    return (items: items, total: total);
  }

  /// 返回 null 表示这次查询失败（调用方退回 LIKE），空列表才是真的没匹配。
  List<int>? _ftsSearch(String q, {int limit = 500}) {
    try {
      final terms = q
          .split(RegExp(r'\s+'))
          .where((t) => t.isNotEmpty)
          .map((t) => '"${t.replaceAll('"', '')}"*')
          .join(' ');
      if (terms.isEmpty) return const [];
      final rs = _db.select(
        'SELECT rowid FROM articles_fts WHERE articles_fts MATCH ? ORDER BY rank LIMIT ?',
        [terms, limit],
      );
      return rs.map((r) => r['rowid'] as int).toList(growable: false);
    } catch (e) {
      _ftsReady = false;
      unawaited(Diag.log('[db] FTS 查询失败，搜索退回 LIKE：$e'));
      return null;
    }
  }

  /// 最新一篇（先按发布时间，再按入库时间）。点通知就跳这里。
  Article? latestArticle() {
    final rs = _db.select('''
      SELECT a.*, f.title AS feed_title, f.translate_mode AS feed_translate_mode
      FROM articles a JOIN feeds f ON f.id = a.feed_id
      ORDER BY COALESCE(a.published_at, a.created_at) DESC, a.id DESC
      LIMIT 1''');
    return rs.isEmpty ? null : Article.fromRow(rs.first);
  }

  /// 批量取文章（列表翻译等场景用，避开逐条查询）
  Map<int, Article> articlesByIds(Iterable<int> ids) {
    final all = ids.toSet().toList(growable: false);
    final out = <int, Article>{};
    const chunk = 500;
    for (var i = 0; i < all.length; i += chunk) {
      final part = all.sublist(i, i + chunk > all.length ? all.length : i + chunk);
      if (part.isEmpty) continue;
      final holes = List.filled(part.length, '?').join(',');
      final rows = _db.select('''
        SELECT a.*, f.title AS feed_title, f.translate_mode AS feed_translate_mode
        FROM articles a JOIN feeds f ON f.id = a.feed_id
        WHERE a.id IN ($holes)''', part);
      for (final r in rows) {
        final a = Article.fromRow(r);
        out[a.id] = a;
      }
    }
    return out;
  }

  /// 只查显示模式：列表翻译补译文时确认当前模式，不用整行重读
  String? viewModeOf(int id) {
    final rs = _db.select('SELECT view_mode FROM articles WHERE id = ?', [id]);
    if (rs.isEmpty) return null;
    return rs.first['view_mode'] as String?;
  }

  Article? article(int id) {
    final rs = _db.select('''
      SELECT a.*, f.title AS feed_title, f.translate_mode AS feed_translate_mode
      FROM articles a JOIN feeds f ON f.id = a.feed_id WHERE a.id = ?''', [id]);
    return rs.isEmpty ? null : Article.fromRow(rs.first);
  }

  int countArticles({
    int? feedId,
    String? folder,
    bool unreadOnly = false,
    bool starredOnly = false,
    String query = '',
    int? dateFrom,
    int? dateTo,
  }) {
    final f = _filters(
      feedId: feedId,
      folder: folder,
      unreadOnly: unreadOnly,
      starredOnly: starredOnly,
      query: query,
      dateFrom: dateFrom,
      dateTo: dateTo,
    );
    final rs = _db.select(
      '''SELECT COUNT(*) AS c FROM articles a
         ${f.where.isEmpty ? '' : 'WHERE ${f.where.join(' AND ')}'}''',
      f.args,
    );
    return rs.first['c'] as int;
  }

  /// 返回新插入的条数
  /// 返回新插入的条数；[onInserted] 拿到每条新文章的 id（列表翻译用）
  int insertArticles(
    int feedId,
    List<ParsedItem> items, {
    required int Function() now,
    void Function(int id)? onInserted,
  }) {
    if (items.isEmpty) return 0;
    var inserted = 0;
    // 已存在且这轮带着视频/音频内容的文章：一次查出来，别在循环里逐条 SELECT
    final mediaGuids = [
      for (final it in items)
        if (it.contentHtml != null && _mediaTagRe.hasMatch(it.contentHtml!)) it.guid,
    ];
    final existingMedia = <String, Map<String, Object?>>{};
    if (mediaGuids.isNotEmpty) {
      const chunk = 500;
      for (var i = 0; i < mediaGuids.length; i += chunk) {
        final part = mediaGuids.sublist(
          i,
          i + chunk > mediaGuids.length ? mediaGuids.length : i + chunk,
        );
        final holes = List.filled(part.length, '?').join(',');
        final rows = _db.select(
          'SELECT id, guid, summary_html, content_html FROM articles '
          'WHERE feed_id = ? AND guid IN ($holes)',
          [feedId, ...part],
        );
        for (final r in rows) {
          existingMedia[r['guid'] as String] = r;
        }
      }
    }
    _db.execute('BEGIN IMMEDIATE');
    try {
      final stmt = _db.prepare('''
        INSERT OR IGNORE INTO articles
          (feed_id, guid, url, title, author, published_at, summary_html, content_html, created_at)
        VALUES (?,?,?,?,?,?,?,?,?)''');
      for (final it in items) {
        final title = it.title.trim().isEmpty ? '(无标题)' : it.title.trim();
        stmt.execute([
          feedId,
          it.guid,
          it.url,
          title,
          it.author,
          it.publishedAt?.millisecondsSinceEpoch,
          it.summaryHtml,
          it.contentHtml,
          now(),
        ]);
        if (_db.updatedRows > 0) {
          inserted++;
          _ftsIndex(_db.lastInsertRowId, title, it.summaryHtml ?? '');
          onInserted?.call(_db.lastInsertRowId);
          continue;
        }
        // 已存在的文章：ENCLOSURE / media:content 之前没解析出来时，
        // 老文章只存了文字描述。重新拉到带视频/音频的新内容就补写进去，
        // 并作废旧块缓存，否则旧订阅永远不会出现视频。
        final row = existingMedia[it.guid];
        if (row != null && it.contentHtml != null && _mediaTagRe.hasMatch(it.contentHtml!)) {
          final oldSummary = row['summary_html'] as String?;
          final oldContent = row['content_html'] as String?;
          bool hasMedia(String? s) => s != null && _mediaTagRe.hasMatch(s);
          if (!hasMedia(oldContent) && !hasMedia(oldSummary)) {
            final id = row['id'] as int;
            _db.execute(
              'UPDATE articles SET summary_html = ?, content_html = ?, '
              'feed_blocks_json = NULL, snippet = NULL, snippet_tr = NULL WHERE id = ?',
              [it.summaryHtml ?? oldSummary, it.contentHtml, id],
            );
            _db.execute(
              "DELETE FROM translations WHERE article_id = ? AND source = 'feed'",
              [id],
            );
          }
        }
      }
      stmt.close();
      _db.execute('COMMIT');
    } catch (e) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    return inserted;
  }

  /// 局域网同步进来的文章：按 (feed_id, guid) 合并。
  ///
  /// 已读 / 收藏只取并集（任一端有过就算），不传播「取消已读」；
  /// 正文只在本地为空时才从对方补，绝不覆盖本机已经抓好的内容。
  /// 返回 0 = 没变化，1 = 新增，2 = 有更新。
  int mergeSyncedArticle(
    int feedId, {
    required String guid,
    required String title,
    String? url,
    String? author,
    int? publishedAt,
    int? createdAt,
    String? summaryHtml,
    String? contentHtml,
    String? feedBlocksJson,
    String? webBlocksJson,
    String? contentSource,
    String? viewMode,
    String? snippet,
    int wordCount = 0,
    bool read = false,
    bool starred = false,
    bool withContent = true,
    bool withRead = true,
    bool withStarred = true,
  }) {
    if (guid.isEmpty) return 0;
    final rows = _db.select(
      'SELECT id, read, starred, summary_html, content_html, feed_blocks_json, '
      'web_blocks_json, content_source, snippet, word_count FROM articles '
      'WHERE feed_id = ? AND guid = ?',
      [feedId, guid],
    );

    if (rows.isEmpty) {
      final created = createdAt ?? DateTime.now().millisecondsSinceEpoch;
      _db.execute(
        '''INSERT INTO articles(
            feed_id, guid, url, title, author, published_at, summary_html, content_html,
            feed_blocks_json, web_blocks_json, content_source, view_mode, snippet,
            word_count, created_at, read, starred)
           VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)''',
        [
          feedId,
          guid,
          url,
          title.isEmpty ? '(无标题)' : title,
          author,
          publishedAt,
          withContent ? summaryHtml : null,
          withContent ? contentHtml : null,
          withContent ? feedBlocksJson : null,
          withContent ? webBlocksJson : null,
          withContent ? contentSource : null,
          withContent ? viewMode : null,
          withContent ? snippet : null,
          withContent ? wordCount : 0,
          created,
          withRead && read ? 1 : 0,
          withStarred && starred ? 1 : 0,
        ],
      );
      _ftsIndex(
        _db.lastInsertRowId,
        title,
        withContent ? (summaryHtml ?? '') : '',
      );
      return 1;
    }

    final row = rows.first;
    final oldRead = (row['read'] as int? ?? 0) != 0;
    final oldStarred = (row['starred'] as int? ?? 0) != 0;
    final newRead = oldRead || (withRead && read);
    final newStarred = oldStarred || (withStarred && starred);

    String? fill(String? local, String? remote) {
      if (!withContent) return local;
      if (local != null && local.isNotEmpty) return local;
      return (remote == null || remote.isEmpty) ? local : remote;
    }

    final newSummary = fill(row['summary_html'] as String?, summaryHtml);
    final newContent = fill(row['content_html'] as String?, contentHtml);
    final newFeedBlocks = fill(row['feed_blocks_json'] as String?, feedBlocksJson);
    final newWebBlocks = fill(row['web_blocks_json'] as String?, webBlocksJson);
    final newSnippet = fill(row['snippet'] as String?, snippet);
    final oldWords = (row['word_count'] as int?) ?? 0;
    final newWords = oldWords > 0 ? oldWords : (withContent ? wordCount : 0);

    final changed = newRead != oldRead ||
        newStarred != oldStarred ||
        newSummary != row['summary_html'] ||
        newContent != row['content_html'] ||
        newFeedBlocks != row['feed_blocks_json'] ||
        newWebBlocks != row['web_blocks_json'] ||
        newSnippet != row['snippet'] ||
        newWords != oldWords;
    if (!changed) return 0;

    final id = row['id'] as int;
    _db.execute(
      'UPDATE articles SET read = ?, starred = ?, summary_html = ?, content_html = ?, '
      'feed_blocks_json = ?, web_blocks_json = ?, snippet = ?, word_count = ? WHERE id = ?',
      [
        newRead ? 1 : 0,
        newStarred ? 1 : 0,
        newSummary,
        newContent,
        newFeedBlocks,
        newWebBlocks,
        newSnippet,
        newWords,
        id,
      ],
    );
    final indexChanged = newSummary != row['summary_html'] ||
        newFeedBlocks != row['feed_blocks_json'] ||
        newWebBlocks != row['web_blocks_json'];
    if (indexChanged) {
      final titleRow = _db.select('SELECT title FROM articles WHERE id = ?', [id]);
      if (titleRow.isNotEmpty) {
        final body = _searchBodyOf({
          'summary_html': newSummary,
          'feed_blocks_json': newFeedBlocks,
          'web_blocks_json': newWebBlocks,
          'content_source': row['content_source'],
        });
        _ftsIndex(id, titleRow.first['title'] as String, body);
      }
    }
    return 2;
  }

  void _ftsIndex(int articleId, String title, String body) {
    if (!_ftsReady) return;
    try {
      _db.execute('DELETE FROM articles_fts WHERE rowid = ?', [articleId]);
      _db.execute('INSERT INTO articles_fts(rowid, title, body) VALUES(?,?,?)', [
        articleId,
        title,
        _plain(body),
      ]);
    } catch (e) {
      // 写失败宁可整体退回 LIKE，也不要留下搜不到东西的假索引
      _ftsReady = false;
      unawaited(Diag.log('[db] FTS 写入失败，搜索退回 LIKE：$e'));
    }
  }

  /// 分别存两套正文：订阅源自带的、从网页抓的，供阅读页来回切
  void saveBlocks(int articleId, List<Block> blocks, ContentSource source) {
    unawaited(Diag.log('[db] saveBlocks id=$articleId source=${source.name} blocks=${blocks.length}'));
    final text = blocks.map((b) => b.text).join('\n');
    final json = Block.encodeList(blocks);
    final column = source == ContentSource.web ? 'web_blocks_json' : 'feed_blocks_json';
    // 列表摘要取第一段有意义的正文，保证列表和阅读页看到的是同一份内容
    final snippet = _snippetOf(blocks);
    _db.execute(
      'UPDATE articles SET $column = ?, content_source = ?, word_count = ?, fetched_at = ?, '
      'snippet = ?, fetch_failed_at = NULL WHERE id = ?',
      [
        json,
        source.name,
        _wordCount(text),
        DateTime.now().millisecondsSinceEpoch,
        snippet,
        articleId,
      ],
    );
    final title = _db.select('SELECT title FROM articles WHERE id = ?', [articleId]);
    if (_ftsReady && title.isNotEmpty) {
      _ftsIndex(articleId, title.first['title'] as String, text);
    }
  }

  static String _snippetOf(List<Block> blocks) {
    for (final b in blocks) {
      if (!b.translatable) continue;
      final t = b.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (t.length >= 12) return t.length > 240 ? '${t.substring(0, 240)}…' : t;
    }
    return '';
  }

  /// 只更新列表摘要（正文已缓存的老数据补算时用）
  void setSnippet(int articleId, String snippet) =>
      _db.execute('UPDATE articles SET snippet = ? WHERE id = ?', [snippet, articleId]);

  /// 标题译文单独存一份，列表直接能查
  void saveTitleTranslation(int articleId, String text) =>
      _db.execute('UPDATE articles SET title_tr = ? WHERE id = ?', [text, articleId]);

  /// 列表摘要的译文
  void saveSnippetTranslation(int articleId, String text) =>
      _db.execute('UPDATE articles SET snippet_tr = ? WHERE id = ?', [text, articleId]);

  /// 列表翻译专用：只在还没有译文时写入。
  /// 正文翻译（阅读页）优先级更高，任何时候都能覆盖；
  /// 反过来，列表翻译不能盖掉正文翻出来的结果。
  bool saveTitleTranslationIfEmpty(int articleId, String text) {
    _db.execute(
      "UPDATE articles SET title_tr = ? WHERE id = ? AND (title_tr IS NULL OR title_tr = '')",
      [text, articleId],
    );
    return _db.updatedRows > 0;
  }

  bool saveSnippetTranslationIfEmpty(int articleId, String text) {
    _db.execute(
      "UPDATE articles SET snippet_tr = ? WHERE id = ? AND (snippet_tr IS NULL OR snippet_tr = '')",
      [text, articleId],
    );
    return _db.updatedRows > 0;
  }

  /// 只有用户/正文还没定过显示模式时才写，别把人家选的模式顶掉
  bool setViewModeIfOriginal(int articleId, String mode) {
    _db.execute(
      "UPDATE articles SET view_mode = ? WHERE id = ? AND (view_mode IS NULL OR view_mode = 'original')",
      [mode, articleId],
    );
    return _db.updatedRows > 0;
  }

  void clearTitleAndSnippetTranslations(int articleId) => _db.execute(
    'UPDATE articles SET title_tr = NULL, snippet_tr = NULL WHERE id = ?',
    [articleId],
  );

  /// 抓取策略变了之后，这个订阅下已缓存的正文就不作数了，
  /// 否则新设置对老文章永远不生效。
  void clearFeedContent(int feedId) {
    _db.execute(
      'UPDATE articles SET feed_blocks_json = NULL, web_blocks_json = NULL, '
      'snippet = NULL, snippet_tr = NULL, title_tr = NULL, fetch_failed_at = NULL '
      'WHERE feed_id = ?',
      [feedId],
    );
    _db.execute(
      'DELETE FROM translations WHERE article_id IN (SELECT id FROM articles WHERE feed_id = ?)',
      [feedId],
    );
  }

  /// 记住这篇文章当前在阅读页选的是原文/译文/双语
  void setViewMode(int articleId, String mode) =>
      _db.execute('UPDATE articles SET view_mode = ? WHERE id = ?', [mode, articleId]);

  void setContentSource(int articleId, ContentSource source) => _db.execute(
    'UPDATE articles SET content_source = ? WHERE id = ?',
    [source.name, articleId],
  );

  /// 清掉网页抓取的正文块，回到订阅版（下次还能重新抓）
  void clearWebBlocks(int articleId) => _db.execute(
    'UPDATE articles SET web_blocks_json = NULL, '
    "content_source = CASE WHEN content_source = 'web' THEN 'feed' "
    'ELSE content_source END WHERE id = ?',
    [articleId],
  );

  void markRead(int id, bool read) =>
      _db.execute('UPDATE articles SET read = ? WHERE id = ?', [read ? 1 : 0, id]);

  /// 记录/清除「自动抓正文失败」的标记
  void setFetchFailed(int articleId, {required bool failed}) => _db.execute(
    'UPDATE articles SET fetch_failed_at = ? WHERE id = ?',
    [failed ? DateTime.now().millisecondsSinceEpoch : null, articleId],
  );

  /// 批量标记（浏览到即已读时会一次攒好几条）
  void markReadMany(Iterable<int> ids, {bool read = true}) {
    final list = ids.toList(growable: false);
    if (list.isEmpty) return;
    final marks = List.filled(list.length, '?').join(',');
    _db.execute(
      'UPDATE articles SET read = ? WHERE id IN ($marks)',
      [read ? 1 : 0, ...list],
    );
  }

  void markAllRead({int? feedId, String? folder}) {
    if (feedId != null) {
      _db.execute('UPDATE articles SET read = 1 WHERE feed_id = ?', [feedId]);
      return;
    }
    if (folder != null) {
      _db.execute(
        'UPDATE articles SET read = 1 '
        'WHERE feed_id IN (SELECT id FROM feeds WHERE folder = ?)',
        [folder],
      );
      return;
    }
    _db.execute('UPDATE articles SET read = 1');
  }

  void setStarred(int id, bool starred) =>
      _db.execute('UPDATE articles SET starred = ? WHERE id = ?', [starred ? 1 : 0, id]);

  // --------------------------------------------------------- translations

  Map<int, String> translationsFor(
    int articleId,
    String lang, {
    ContentSource source = ContentSource.web,
  }) {
    final rs = _db.select(
      'SELECT block_idx, text FROM translations '
      'WHERE article_id = ? AND lang = ? AND source = ?',
      [articleId, lang, source.name],
    );
    return {for (final r in rs) r['block_idx'] as int: r['text'] as String};
  }

  void saveTranslation(
    int articleId,
    int blockIdx,
    String lang,
    String hash,
    String text, {
    ContentSource source = ContentSource.web,
  }) {
    try {
      _db.execute(
        '''INSERT INTO translations(article_id, block_idx, lang, source, src_hash, text)
           VALUES(?,?,?,?,?,?)
           ON CONFLICT(article_id, block_idx, lang, source)
           DO UPDATE SET src_hash = excluded.src_hash, text = excluded.text''',
        [articleId, blockIdx, lang, source.name, hash, text],
      );
    } on SqliteException catch (e) {
      // 老库的 translations 表可能没有 (article_id, block_idx, lang, source) 这个主键，
      // ON CONFLICT 目标对不上会直接抛错——那就先删再插，别把整篇译文丢掉
      unawaited(Diag.log('[db] saveTranslation ON CONFLICT 失败：$e'));
      _db.execute(
        'DELETE FROM translations WHERE article_id = ? AND block_idx = ? AND lang = ? AND source = ?',
        [articleId, blockIdx, lang, source.name],
      );
      _db.execute(
        'INSERT INTO translations(article_id, block_idx, lang, source, src_hash, text) '
        'VALUES(?,?,?,?,?,?)',
        [articleId, blockIdx, lang, source.name, hash, text],
      );
    }
  }

  void clearTranslations(int articleId, String lang) {
    _db.execute(
      'DELETE FROM translations WHERE article_id = ? AND lang = ?',
      [articleId, lang],
    );
    clearTitleAndSnippetTranslations(articleId);
  }

  /// 只清正文某个来源的块译文；[indices] 为空表示清掉全部块译文（标题保留）。
  void clearBlockTranslations(
    int articleId,
    String lang, {
    ContentSource source = ContentSource.web,
    Iterable<int>? indices,
  }) {
    if (indices == null) {
      _db.execute(
        'DELETE FROM translations WHERE article_id = ? AND lang = ? AND source = ? AND block_idx >= 0',
        [articleId, lang, source.name],
      );
      return;
    }
    for (final idx in indices) {
      _db.execute(
        'DELETE FROM translations WHERE article_id = ? AND block_idx = ? AND lang = ? AND source = ?',
        [articleId, idx, lang, source.name],
      );
    }
  }

  // ------------------------------------------------------------- settings

  String? setting(String key) {
    final rs = _db.select('SELECT value FROM settings WHERE key = ?', [key]);
    return rs.isEmpty ? null : rs.first['value'] as String;
  }

  /// 大块缓存：不进 settings 表，启动时不会被整表读出来。
  ///
  /// 建表也在这里兜一下：热重载时 `_setup()` 已经跑过了，新加的迁移不会补上，
  /// 真让它崩在「no such table」上就太冤了。
  bool _cacheTableReady = false;

  void _ensureCacheTable() {
    if (_cacheTableReady) return;
    _db.execute(
      'CREATE TABLE IF NOT EXISTS cache (key TEXT PRIMARY KEY, value TEXT NOT NULL);',
    );
    _cacheTableReady = true;
  }

  String? cached(String key) {
    _ensureCacheTable();
    final rs = _db.select('SELECT value FROM cache WHERE key = ?', [key]);
    return rs.isEmpty ? null : rs.first['value'] as String;
  }

  void setCached(String key, String value) {
    _ensureCacheTable();
    _db.execute(
      'INSERT INTO cache(key, value) VALUES(?,?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      [key, value],
    );
  }

  /// 删掉某条缓存（比如用户清空问答历史）
  void removeCached(String key) {
    _ensureCacheTable();
    _db.execute('DELETE FROM cache WHERE key = ?', [key]);
  }

  /// 按前缀列出缓存（AI 日报把旧版按批缓存迁到单篇缓存时用）
  Map<String, String> cachedEntries(String prefix) {
    _ensureCacheTable();
    final rs = _db.select(
      'SELECT key, value FROM cache WHERE key LIKE ?',
      ['$prefix%'],
    );
    return {
      for (final r in rs)
        r['key'] as String: r['value'] as String,
    };
  }

  void setSetting(String key, String value) => _db.execute(
    'INSERT INTO settings(key, value) VALUES(?,?) '
    'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
    [key, value],
  );

  Map<String, String> allSettings() => {
    for (final r in _db.select('SELECT key, value FROM settings'))
      r['key'] as String: r['value'] as String,
  };

  void close() => _db.close();

  // ---------------------------------------------------------------- utils

  static final _mediaTagRe = RegExp(r'<(video|audio)\b', caseSensitive: false);

  static String _plain(String html) => html
      .replaceAll(RegExp(r'<[^>]*>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static int _wordCount(String text) {
    if (text.isEmpty) return 0;
    // 中英混排：CJK 按字计，其余按词计
    final cjk = RegExp(r'[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]').allMatches(text).length;
    final words = text
        .replaceAll(RegExp(r'[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]'), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.trim().isNotEmpty)
        .length;
    return cjk + words;
  }
}

/// 从数据库导出的一个「设置」快照用的简单编码，避免再引一个依赖
String encodeJson(Object o) => jsonEncode(o);

/// 库里的缓存占用（字节）
class CacheUsage {
  const CacheUsage({
    required this.database,
    required this.content,
    required this.translations,
    required this.articles,
  });

  /// 数据库本身占的空间
  final int database;

  /// 正文块 / 原始 HTML / 摘要
  final int content;

  /// 译文（段落译文 + 列表标题摘要译文）
  final int translations;

  final int articles;

  int get cache => content + translations;
}
