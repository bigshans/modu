import 'dart:convert';

import 'package:xml/xml.dart';

import '../data/db.dart';
import '../data/models.dart';
import 'feed_identity.dart';

class OpmlEntry {
  OpmlEntry({
    required this.title,
    required this.xmlUrl,
    this.siteUrl,
    this.folder,
    this.updatedAt,
  });

  final String title;
  final String xmlUrl;
  final String? siteUrl;

  /// 在 OPML 里所处的文件夹（嵌套文件夹用 "父 / 子" 表示）
  final String? folder;

  /// 订阅在这台设备上最后一次被改动的时刻（毫秒）。
  /// 只有 modu 自己导出的文件才有；别人的 OPML 里没有，按「不知道」处理。
  final int? updatedAt;
}

class OpmlDocument {
  OpmlDocument({required this.title, required this.entries});
  final String title;
  final List<OpmlEntry> entries;
}

/// 容错解码：去 BOM、UTF-8 优先，实在不行退回 latin1。
/// 导出工具五花八门，不能因为编码就把整个导入废掉。
String decodeOpmlBytes(List<int> bytes) {
  var start = 0;
  if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
    start = 3; // UTF-8 BOM
  }
  final body = bytes.sublist(start);
  try {
    return utf8.decode(body);
  } on FormatException {
    // utf8 解不动就按 latin1 来：标签都是 ASCII，解析照样能过，
    // 标题最多是乱码，但比 allowMalformed 的满屏替换字符强
    return latin1.decode(body, allowInvalid: true);
  }
}

class OpmlFormatException implements Exception {
  OpmlFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 解析 OPML。支持任意层级 `<outline>` 嵌套，
/// 带 `xmlUrl` 的是订阅，外层 outline 的 text/title 就是文件夹名。
OpmlDocument parseOpml(String raw) {
  XmlDocument doc;
  try {
    doc = XmlDocument.parse(raw);
  } on XmlException catch (e) {
    throw OpmlFormatException('不是有效的 OPML：${e.message}');
  }

  final root = doc.rootElement;
  if (root.localName.toLowerCase() != 'opml') {
    throw OpmlFormatException('根节点是 <${root.localName}>，不是 OPML');
  }

  final head = root.childElements.where((e) => e.localName == 'head').firstOrNull;
  final title = head == null
      ? ''
      : (head.childElements.where((e) => e.localName == 'title').firstOrNull?.innerText.trim() ?? '');

  final body = root.childElements.where((e) => e.localName == 'body').firstOrNull;
  if (body == null) throw OpmlFormatException('OPML 里没有 <body>');

  final entries = <OpmlEntry>[];
  final seen = <String>{};
  _walk(body, const [], entries, seen);

  return OpmlDocument(title: title, entries: entries);
}

void _walk(
  XmlElement parent,
  List<String> path,
  List<OpmlEntry> out,
  Set<String> seen,
) {
  for (final el in parent.childElements) {
    if (el.localName != 'outline') continue;

    final xmlUrl = (el.getAttribute('xmlUrl') ?? el.getAttribute('xmlurl') ?? '').trim();
    final label = _label(el);

    if (xmlUrl.isNotEmpty) {
      if (!seen.add(xmlUrl)) continue; // OPML 里同一个源重复出现很常见
      out.add(OpmlEntry(
        title: label,
        xmlUrl: xmlUrl,
        siteUrl: (el.getAttribute('htmlUrl') ?? el.getAttribute('htmlurl'))?.trim(),
        folder: path.isEmpty ? null : path.join(' / '),
        updatedAt: _updatedAtOf(el),
      ));
      continue;
    }

    // 没有 xmlUrl 的 outline 是文件夹，递归
    _walk(el, label.isEmpty ? path : [...path, label], out, seen);
  }
}

String _label(XmlElement el) =>
    (el.getAttribute('text') ?? el.getAttribute('title') ?? '').trim();

/// 取 `updatedAt` 属性，前缀（modu:）忽略；解不出来就当没有
int? _updatedAtOf(XmlElement el) {
  for (final a in el.attributes) {
    if (a.name.local != 'updatedAt') continue;
    return int.tryParse(a.value.trim());
  }
  return null;
}

class ImportResult {
  const ImportResult({required this.added, required this.skipped, this.updated = 0});
  final int added;
  final int updated;
  final int skipped;

  int get total => added + updated + skipped;

  ImportResult operator +(ImportResult other) => ImportResult(
    added: added + other.added,
    updated: updated + other.updated,
    skipped: skipped + other.skipped,
  );
}

/// 把解析出来的条目写进库：已存在的源默认跳过，新源按 OPML 里的文件夹归类。
/// 不联网——内容交给随后的后台刷新。
///
/// `merge: true` 时按 `updatedAt` 做 last-write-wins：对方那边改得更晚的标题 /
/// 文件夹会覆盖本机（局域网双向同步用）。对方没带 `updatedAt`（别人的 OPML）
/// 一律只补新订阅，不动已有条目。
ImportResult importOpmlEntries(
  Db db,
  List<OpmlEntry> entries, {
  bool merge = false,
}) {
  var added = 0;
  var updated = 0;
  var skipped = 0;
  // 本地清单随着新增不断变长，「同一个订阅」的判定也要看得到刚加进来的
  final local = [...db.feeds()];
  for (final e in entries) {
    final existing = matchFeed(local, e.xmlUrl);
    if (existing == null) {
      final id = db.addFeed(
        url: e.xmlUrl,
        title: e.title.isNotEmpty ? e.title : e.xmlUrl,
        siteUrl: e.siteUrl,
        folder: e.folder,
        updatedAt: e.updatedAt,
      );
      final fresh = db.feed(id);
      if (fresh != null) local.add(fresh);
      added++;
      continue;
    }
    if (merge) {
      final remote = e.updatedAt;
      final localAt = existing.updatedAt ?? existing.addedAt;
      if (remote != null && remote > localAt) {
        final folder = (e.folder == null || e.folder!.trim().isEmpty) ? null : e.folder!.trim();
        final folderChanged = (existing.folder ?? '') != (folder ?? '');
        final titleChanged = existing.title != (e.title.isNotEmpty ? e.title : existing.title);
        if (titleChanged || folderChanged) {
          db.applyRemoteFeed(
            existing.id,
            title: e.title.isNotEmpty ? e.title : existing.title,
            folder: folder,
            siteUrl: e.siteUrl,
            updatedAt: remote,
          );
          updated++;
          continue;
        }
        // 内容一样，只是时间戳旧：对齐一下时间，免得每次同步都手痒
        db.applyRemoteFeed(
          existing.id,
          title: existing.title,
          folder: existing.folder,
          siteUrl: existing.siteUrl,
          updatedAt: remote,
        );
      }
    }
    skipped++;
  }
  return ImportResult(added: added, updated: updated, skipped: skipped);
}

/// 导出成 OPML，文件夹结构原样保留，方便换设备或在别的阅读器里打开
String exportOpml(List<Feed> feeds, {String title = '墨读RSS订阅'}) {
  final grouped = <String, List<Feed>>{};
  for (final f in feeds) {
    final folder = (f.folder == null || f.folder!.isEmpty) ? '' : f.folder!;
    grouped.putIfAbsent(folder, () => []).add(f);
  }

  final buf = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<opml version="2.0" xmlns:modu="https://modu.aerian.dev/opml">')
    ..writeln('  <head>')
    ..writeln('    <title>${_escapeXml(title)}</title>')
    ..writeln('    <dateCreated>${_rfc822(DateTime.now())}</dateCreated>')
    ..writeln('  </head>')
    ..writeln('  <body>');

  void writeOutline(Feed f, String indent) {
    final site = f.siteUrl == null ? '' : ' htmlUrl="${_escapeXml(f.siteUrl!)}"';
    // modu:updatedAt 给双向同步做 last-write-wins；别的阅读器忽略它
    final stamp = ' modu:updatedAt="${f.updatedAt ?? f.addedAt}"';
    buf.writeln('$indent<outline type="rss" text="${_escapeXml(f.title)}" '
        'title="${_escapeXml(f.title)}" xmlUrl="${_escapeXml(f.url)}"$site$stamp/>');
  }

  for (final entry in grouped.entries) {
    if (entry.key.isEmpty) {
      for (final f in entry.value) {
        writeOutline(f, '    ');
      }
      continue;
    }
    buf.writeln('    <outline text="${_escapeXml(entry.key)}" '
        'title="${_escapeXml(entry.key)}">');
    for (final f in entry.value) {
      writeOutline(f, '      ');
    }
    buf.writeln('    </outline>');
  }

  buf
    ..writeln('  </body>')
    ..writeln('</opml>');
  return buf.toString();
}

String _escapeXml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

String _rfc822(DateTime t) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  String two(int n) => n.toString().padLeft(2, '0');
  final u = t.toUtc();
  return '${days[u.weekday - 1]}, ${two(u.day)} ${months[u.month - 1]} ${u.year} '
      '${two(u.hour)}:${two(u.minute)}:${two(u.second)} GMT';
}
