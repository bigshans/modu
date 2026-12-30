import 'dart:convert';
import 'dart:isolate';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as htmlp;

import 'defuddle.dart';
import 'details_markup.dart';
import 'markdown.dart';
import 'models.dart';
import 'math_markup.dart';

class ExtractedArticle {
  ExtractedArticle({
    required this.title,
    required this.blocks,
    this.byline = '',
    this.description = '',
    this.site = '',
    this.published = '',
    this.leadImage = '',
    this.language = '',
  });

  final String title;
  final String byline;
  final String description;
  final String site;
  final String published;
  final String leadImage;
  final String language;
  final List<Block> blocks;

  int get charCount => blocks.fold(0, (n, b) => n + b.text.length);

  /// 当前正文的 Markdown 版本（Defuddle/Turndown 风格转换）。
  String toMarkdown({String? url}) => blocksToMarkdown(blocks, baseUrl: url);
}

/// Defuddle 风格的正文提取：去噪 → 选主容器 → 隐藏元素/选择器/打分清理 →
/// 内容模式清理 → 标准化 → 切块。比原来的 readability 思路更保守（少删正文），
/// 同时把标题、图片、代码块等结构标准化得更干净。
ExtractedArticle extractReadable(String rawHtml, {String? url}) {
  final base = url == null ? null : Uri.tryParse(url);
  final doc = htmlp.parse(rawHtml);
  _stripTranslationArtifacts(doc);
  normalizeMath(doc);

  // 元数据要在删 <script> 之前取（JSON-LD 常放在 script 里）
  final meta = _extractMetadata(doc);

  // <base href> 决定相对链接怎么转绝对
  var effectiveBase = base;
  final baseEl = doc.querySelector('base[href]');
  if (baseEl != null && base != null) {
    try {
      effectiveBase = base.resolve(baseEl.attributes['href'] ?? '');
    } catch (_) {}
  }

  _prepareDocument(doc);

  final root = _extractRoot(
    doc,
    title: meta.title,
    url: url ?? '',
  );
  if (root == null) {
    return ExtractedArticle(
      title: meta.title,
      blocks: const [],
      byline: meta.byline,
      description: meta.description,
      site: meta.site,
      published: meta.published,
      leadImage: meta.image,
      language: meta.language,
    );
  }

  _cleanup(root, effectiveBase);

  var blocks = <Block>[];
  _collectBlocks(root, blocks, effectiveBase);
  blocks = _dedupe(blocks);

  return ExtractedArticle(
    title: meta.title,
    blocks: blocks,
    byline: meta.byline,
    description: meta.description,
    site: meta.site,
    published: meta.published,
    leadImage: meta.image,
    language: meta.language,
  );
}

/// 异步版本：把解析/提取放到后台 isolate，避免大页面卡住 UI（内嵌浏览器阅读模式用）。
Future<ExtractedArticle> extractReadableAsync(String rawHtml, {String? url}) {
  return Isolate.run(() => extractReadable(rawHtml, url: url));
}

/// 选主容器 + 清理 + 标准化；结果太短时按 Defuddle 的重试策略放宽。
dom.Element? _extractRoot(dom.Document baseDoc, {required String title, required String url}) {
  dom.Element? attempt({
    bool removePartial = true,
    bool removeHidden = true,
    bool removeScoring = true,
    bool removePatterns = true,
    bool standardize = true,
  }) {
    final clone = baseDoc.clone(true);
    final root = pickMainContent(clone) ?? clone.body;
    if (root == null) return null;

    if (removeHidden) removeHiddenElements(root);
    removeBySelectors(root, removePartial: removePartial);
    if (removeScoring) removeLowScoringBlocks(root);
    if (removePatterns) removeByContentPatterns(root, title: title, url: url);
    if (standardize) standardizeContent(root, title: title);
    return root;
  }

  var root = attempt();
  if (root == null) return null;
  var words = defuddleWordCount(root.text);

  // 正文很少：可能是模糊选择器删过头，先关掉再试
  if (words < 120) {
    final alt = attempt(removePartial: false);
    if (alt != null && defuddleWordCount(alt.text) > words * 2) {
      root = alt;
      words = defuddleWordCount(alt.text);
    }
  }
  // 还是很少：可能正文被 hidden/display:none 包装（懒渲染页面）
  if (words < 60) {
    final alt = attempt(removeHidden: false, removePartial: false);
    if (alt != null && defuddleWordCount(alt.text) > words * 2) {
      root = alt;
      words = defuddleWordCount(alt.text);
    }
  }
  // 仍然很少：可能是列表页/卡片页，放宽打分和内容模式清理
  if (words < 60) {
    final alt = attempt(
      removeScoring: false,
      removePartial: false,
      removePatterns: false,
    );
    if (alt != null && defuddleWordCount(alt.text) > words) {
      root = alt;
    }
  }
  return root;
}

/// 元数据提取：meta 标签 → JSON-LD schema.org → 文档标题 / h1。
({String title, String byline, String description, String site, String published, String image, String language})
    _extractMetadata(dom.Document doc) {
  String meta(String prop) {
    for (final sel in [
      'meta[property="$prop"]',
      'meta[name="$prop"]',
    ]) {
      final el = doc.querySelector(sel);
      final v = el?.attributes['content']?.trim();
      if (v != null && v.isNotEmpty) return v;
    }
    return '';
  }

  final schema = _schemaArticle(doc);

  var title = meta('og:title');
  if (title.isEmpty) title = meta('twitter:title');
  if (title.isEmpty) title = _schemaString(schema?['headline']);
  if (title.isEmpty) title = _schemaString(schema?['name']);
  if (title.isEmpty) {
    final t = doc.querySelector('title')?.text.trim() ?? '';
    if (t.isNotEmpty) {
      // "标题 - 站点名" → 标题
      title = t.replaceAll(RegExp(r'\s*[|\-–—]\s*[^|\-–—]{1,30}$'), '').trim();
    }
  }
  if (title.isEmpty) title = doc.querySelector('h1')?.text.trim() ?? '';

  var byline = meta('author');
  if (byline.isEmpty) {
    final schemaAuthor = _schemaAuthor(schema?['author']);
    if (schemaAuthor.isNotEmpty) byline = schemaAuthor;
  }
  if (byline.isEmpty) {
    for (final sel in const [
      'meta[property="article:author"]',
      '[rel="author"]',
      '.byline',
      '.author',
    ]) {
      final el = doc.querySelector(sel);
      if (el == null) continue;
      var v = (el.attributes['content'] ?? el.text).trim();
      if (v.startsWith('http://') || v.startsWith('https://')) continue;
      if (v.isNotEmpty && v.length < 60) {
        byline = v;
        break;
      }
    }
  }

  var description = meta('og:description');
  if (description.isEmpty) description = meta('description');
  if (description.isEmpty) description = _schemaString(schema?['description']);

  var site = meta('og:site_name');
  if (site.isEmpty) {
    site = _schemaString(schema?['publisher'] is Map
        ? (schema?['publisher'] as Map)['name']
        : null);
  }

  var published = meta('article:published_time');
  if (published.isEmpty) published = _schemaString(schema?['datePublished']);

  var image = meta('og:image');
  if (image.isEmpty) {
    final raw = schema?['image'];
    if (raw is String) {
      image = raw.trim();
    } else if (raw is Map) {
      image = _schemaString(raw['url']);
    } else if (raw is List && raw.isNotEmpty) {
      final first = raw.first;
      image = first is String ? first.trim() : _schemaString(first is Map ? first['url'] : null);
    }
  }

  var language = (doc.querySelector('html')?.attributes['lang'] ?? '').trim();
  if (language.isEmpty) language = meta('og:locale');

  return (
    title: title,
    byline: byline,
    description: description,
    site: site,
    published: published,
    image: image,
    language: language,
  );
}

Map<String, dynamic>? _schemaArticle(dom.Document doc) {
  for (final script in doc.querySelectorAll('script[type="application/ld+json"]')) {
    final raw = script.text.trim();
    if (raw.isEmpty) continue;
    dynamic data;
    try {
      data = jsonDecode(raw);
    } catch (_) {
      continue;
    }
    Map<String, dynamic>? best;
    void consider(dynamic node) {
      if (node is List) {
        for (final item in node) {
          consider(item);
        }
        return;
      }
      if (node is! Map) return;
      final map = Map<String, dynamic>.from(node);
      if (map['@graph'] != null) consider(map['@graph']);
      final types = <String>[];
      final type = map['@type'];
      if (type is String) types.add(type);
      if (type is List) {
        for (final t in type) {
          if (t is String) types.add(t);
        }
      }
      final isArticle = types.any((t) =>
          t.contains('Article') ||
          t == 'BlogPosting' ||
          t == 'ReportageNewsArticle' ||
          t == 'WebPage');
      if (isArticle && (map['articleBody'] != null || map['headline'] != null || map['name'] != null)) {
        best ??= map;
      }
    }

    consider(data);
    if (best != null) return best;
  }
  return null;
}

String _schemaString(dynamic value) {
  if (value == null) return '';
  if (value is String) return value.trim();
  if (value is num) return '$value';
  if (value is Map) {
    final v = value['name'] ?? value['@value'] ?? value['url'];
    return _schemaString(v);
  }
  if (value is List) {
    for (final item in value) {
      final s = _schemaString(item);
      if (s.isNotEmpty) return s;
    }
  }
  return '';
}

String _schemaAuthor(dynamic value) {
  if (value == null) return '';
  if (value is String) return value.trim();
  if (value is Map) return _schemaString(value['name'] ?? value);
  if (value is List) {
    for (final item in value) {
      final s = _schemaAuthor(item);
      if (s.isNotEmpty) return s;
    }
  }
  return '';
}

/// 万一传进来的 HTML 里还带着内嵌浏览器的译文包装（.modu-tr/.modu-src 等），
/// 先剥掉：已经翻译的内容不能当成原文，公式副本也不能混进来。
void _stripTranslationArtifacts(dom.Document doc) {
  for (final sel in const [
    '.modu-tr',
    '.modu-table-tr',
    '[data-modu-tbl-for]',
    '.modu-f-copy',
  ]) {
    for (final el in doc.querySelectorAll(sel).toList()) {
      el.remove();
    }
  }
  for (final sp in doc.querySelectorAll('.modu-src').toList()) {
    final parent = sp.parent;
    if (parent == null) continue;
    parent.insertBefore(dom.Text(sp.text), sp);
    sp.remove();
  }
  for (final el in doc.querySelectorAll('[data-modu-id], [data-modu-tr], [data-modu-tbl-src], .modu-f-src')
      .toList()) {
    el.attributes.remove('data-modu-id');
    el.attributes.remove('data-modu-tr');
    el.attributes.remove('data-modu-tbl-src');
    final cls = el.attributes['class'];
    if (cls != null && cls.contains('modu-f-src')) {
      final kept = cls
          .split(RegExp(r'\s+'))
          .where((c) => c.isNotEmpty && c != 'modu-f-src')
          .join(' ');
      if (kept.isEmpty) {
        el.attributes.remove('class');
      } else {
        el.attributes['class'] = kept;
      }
    }
  }
}

/// 选主容器前的清理：剥掉脚本样式等不可见元素，提升 noscript/懒加载图片。
void _prepareDocument(dom.Document doc) {
  prepareImages(doc);
  const junkTags = {
    'script', 'style', 'link', 'meta', 'noscript', 'template', 'object',
    'embed', 'canvas', 'svg', 'dialog', 'select', 'textarea',
  };
  // 一次遍历搞定，原先 12 个选择器各扫一遍大文档
  for (final el in doc.querySelectorAll('*').toList()) {
    final tag = el.localName;
    if (tag != null && junkTags.contains(tag)) {
      el.remove();
      continue;
    }
    if (tag == 'input' && (el.attributes['type'] ?? '').toLowerCase() != 'checkbox') {
      el.remove();
    }
  }
}

const _blockTags = {
  'p', 'pre', 'blockquote', 'div', 'section', 'article', 'main',
  'ul', 'ol', 'table', 'figure', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
  'details',
};

void _cleanup(dom.Element root, Uri? base) {
  for (final el in root.querySelectorAll('*').toList()) {
    if (isMathElement(el)) {
      final tex = el.attributes[kMathTexAttr] ?? '';
      final display = el.attributes[kMathDisplayAttr] ?? 'false';
      el.attributes.clear();
      el.attributes['class'] = kMathClass;
      el.attributes[kMathTexAttr] = tex;
      el.attributes[kMathDisplayAttr] = display;
      continue;
    }
    switch (el.localName) {
      case 'script' || 'style' || 'form' || 'input' || 'button' || 'nav':
        el.remove();
        continue;
      case 'iframe':
        final src = _abs(el.attributes['src'], base);
        if (src == null || !(src.startsWith('http://') || src.startsWith('https://'))) {
          el.remove();
          continue;
        }
        el.attributes.clear();
        el.attributes['src'] = src;
        el.attributes['loading'] = 'lazy';
        continue;
      case 'details':
        final open = el.attributes['open'];
        el.attributes.clear();
        if (open != null) el.attributes['open'] = open;
        continue;
      case 'a':
        final txt = el.text.trim();
        final href = _abs(el.attributes['href'], base);
        final title = el.attributes['title'];
        if (txt.isEmpty && el.querySelector('img') == null) {
          el.remove();
          continue;
        }
        el.attributes.clear();
        if (href != null) el.attributes['href'] = href;
        if (title != null && title.trim().isNotEmpty) {
          el.attributes['title'] = title.trim();
        }
        continue;
      case 'img':
        final src = _imageSrc(el, base);
        final alt = el.attributes['alt'] ?? '';
        final title = el.attributes['title'];
        el.attributes.clear();
        if (src != null) el.attributes['src'] = src;
        if (alt.isNotEmpty) el.attributes['alt'] = alt;
        if (title != null && title.trim().isNotEmpty) {
          el.attributes['title'] = title.trim();
        }
        continue;
      case 'pre' || 'code':
        final cls = el.attributes['class'];
        final dataLang = el.attributes['data-lang'] ?? el.attributes['data-language'];
        el.attributes.clear();
        if (cls != null) {
          final m = RegExp(r'(?:language|lang)-([a-zA-Z0-9_+#.-]+)').firstMatch(cls);
          if (m != null) el.attributes['class'] = 'language-${m.group(1)}';
        }
        if (dataLang != null && dataLang.trim().isNotEmpty) {
          el.attributes['data-lang'] = dataLang.trim();
        }
        continue;
      case 'video' || 'audio':
        final src = _imageSrc(el, base) ?? _abs(el.attributes['src'], base);
        final poster = _abs(el.attributes['poster'], base);
        el.attributes.clear();
        if (src != null) el.attributes['src'] = src;
        if (poster != null) el.attributes['poster'] = poster;
        if (el.localName == 'video' || el.localName == 'audio') {
          el.attributes['controls'] = '';
        }
        continue;
      case 'source':
        final src = _abs(el.attributes['src'], base);
        final type = el.attributes['type'];
        el.attributes.clear();
        if (src != null) el.attributes['src'] = src;
        if (type != null && type.trim().isNotEmpty) {
          el.attributes['type'] = type.trim();
        }
        continue;
      case 'td' || 'th':
        final colspan = el.attributes['colspan'];
        final rowspan = el.attributes['rowspan'];
        el.attributes.clear();
        if (colspan != null) el.attributes['colspan'] = colspan;
        if (rowspan != null) el.attributes['rowspan'] = rowspan;
        continue;
    }
    // 其它节点：只留白名单属性
    final href = el.attributes['href'];
    final src = el.attributes['src'];
    final alt = el.attributes['alt'];
    final title = el.attributes['title'];
    el.attributes.clear();
    if (href != null) el.attributes['href'] = _abs(href, base) ?? href;
    if (src != null) el.attributes['src'] = _abs(src, base) ?? src;
    if (alt != null) el.attributes['alt'] = alt;
    if (title != null && title.trim().isNotEmpty) el.attributes['title'] = title.trim();
  }
  // 去掉空的容器（倒序一次遍历，避免逐元素 querySelector 扫子树）
  const removable = {'p', 'div', 'span', 'figure', 'section'};
  const keep = {
    'img', 'video', 'audio', 'iframe', 'pre', 'table', 'hr', 'details',
    'picture', 'source', 'br', 'input',
  };
  for (final el in root.querySelectorAll('*').toList().reversed) {
    if (el.parent == null) continue;
    final tag = el.localName;
    if (tag == null || !removable.contains(tag)) continue;
    if (isMathElement(el)) continue;
    if (el.nodes.isEmpty) {
      el.remove();
      continue;
    }
    var hasContent = false;
    for (final child in el.nodes) {
      if (child is dom.Text) {
        if (child.data.trim().isNotEmpty) {
          hasContent = true;
          break;
        }
        continue;
      }
      if (child is dom.Element) {
        final ctag = child.localName;
        if (ctag != null && (keep.contains(ctag) || isMathElement(child))) {
          hasContent = true;
          break;
        }
        // 子容器已经在倒序里清理过，只要还有子节点就说明有内容
        if (child.nodes.isNotEmpty) {
          hasContent = true;
          break;
        }
      }
    }
    if (!hasContent) el.remove();
  }
}

String? _imageSrc(dom.Element img, Uri? base) {
  for (final attr in const ['data-src', 'data-original', 'data-lazy-src', 'data-url', 'src']) {
    final v = img.attributes[attr];
    if (v != null && v.trim().isNotEmpty && !v.startsWith('data:')) {
      return _abs(v.trim(), base);
    }
  }
  final srcset = img.attributes['srcset'];
  if (srcset != null && srcset.trim().isNotEmpty) {
    final first = srcset.split(',').first.trim().split(' ').first;
    if (first.isNotEmpty && !first.startsWith('data:')) return _abs(first, base);
  }
  return null;
}

String? _abs(String? url, Uri? base) {
  if (url == null) return null;
  final u = url.trim();
  if (u.isEmpty) return null;
  final parsed = Uri.tryParse(u);
  if (parsed == null) return u;
  if (parsed.hasScheme) return u;
  if (base == null) return u;
  try {
    return base.resolveUri(parsed).toString();
  } catch (_) {
    return u;
  }
}

void _collectBlocks(dom.Node node, List<Block> out, Uri? base) {
  for (final child in node.nodes.toList()) {
    if (child is dom.Text) {
      final t = child.text.trim();
      if (t.length > 1) {
        out.add(Block(kind: BlockKind.paragraph, html: '<p>${_escape(t)}</p>', text: t));
      }
      continue;
    }
    if (child is! dom.Element) continue;

    final tag = child.localName;
    switch (tag) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        final t = child.text.trim();
        if (t.isEmpty) break;
        out.add(Block(kind: BlockKind.heading, html: child.outerHtml, text: t));

      case 'p':
        _addParagraph(child, out);

      case 'hr':
        out.add(const Block(kind: BlockKind.divider, html: '<hr/>'));

      case 'pre':
        final t = child.text.trim();
        if (t.isEmpty) break;
        out.add(Block(kind: BlockKind.code, html: child.outerHtml, text: t));

      case 'blockquote':
        final t = child.text.trim();
        if (t.isEmpty) break;
        out.add(Block(kind: BlockKind.quote, html: child.outerHtml, text: t));

      case 'ul' || 'ol':
        var index = 0;
        for (final li in child.children) {
          if (li.localName != 'li') continue;
          final t = li.text.trim();
          if (t.isEmpty) continue;
          index++;
          final marker = tag == 'ol' ? '$index.' : '•';
          out.add(Block(
            kind: BlockKind.list,
            html: '<div class="li"><span class="mk">${_escape(marker)}</span>${_inlineHtml(li)}</div>',
            text: t,
          ));
        }

      case 'figure':
        final cap = child.querySelector('figcaption')?.text.trim();
        final seenSrc = <String>{};
        for (final img in child.querySelectorAll('img')) {
          final src = img.attributes['src'];
          if (src == null || src.isEmpty) continue;
          if (!seenSrc.add(src)) continue;
          final alt = img.attributes['alt'] ?? '';
          out.add(Block(
            kind: BlockKind.image,
            html: '<img src="${_escape(src)}" alt="${_escape(alt)}"/>',
          ));
        }
        if (cap != null && cap.isNotEmpty) {
          out.add(Block(
            kind: BlockKind.paragraph,
            html: '<figcaption>${_escape(cap)}</figcaption>',
            text: cap,
          ));
        }
        // 有些站点把视频/音频/iframe 也放在 figure 里
        _addMediaBlocks(child.querySelectorAll('video, audio, iframe'), out);
        // figure 里除图注外还有其它正文块（有些站点拿 figure 当容器）
        for (final c in child.children) {
          if (const {'figcaption', 'img', 'video', 'audio', 'iframe'}
              .contains(c.localName)) {
            continue;
          }
          if (c.localName == 'p') {
            _addParagraph(c, out);
          } else if (_hasBlockChild(c) ||
              c.localName == 'ul' ||
              c.localName == 'ol') {
            _collectBlocks(c, out, base);
          }
        }

      case 'video' || 'audio' || 'iframe':
        _addMediaBlocks([child], out);

      case 'picture':
        final img = child.querySelector('img');
        if (img != null) {
          final src = img.attributes['src'];
          final alt = img.attributes['alt'] ?? '';
          if (src != null) {
            out.add(Block(
              kind: BlockKind.image,
              html: '<img src="${_escape(src)}" alt="${_escape(alt)}"/>',
            ));
          }
        }

      case 'img':
        final src = child.attributes['src'];
        final alt = child.attributes['alt'] ?? '';
        if (src != null) {
          out.add(Block(
            kind: BlockKind.image,
            html: '<img src="${_escape(src)}" alt="${_escape(alt)}"/>',
          ));
        }

      case 'table':
        out.add(Block(kind: BlockKind.table, html: child.outerHtml));

      case 'details':
        final txt = detailsSourceText(child);
        if (txt.isEmpty) break;
        out.add(Block(kind: BlockKind.details, html: child.outerHtml, text: txt));

      case 'div' || 'section' || 'article' || 'main' || 'header' || 'footer':
        // 只含行内元素的 div 当一个段落，否则递归
        if (_hasBlockChild(child)) {
          _collectBlocks(child, out, base);
        } else {
          _addParagraph(child, out);
        }

      case 'span' || 'a' || 'strong' || 'em' || 'b' || 'i' || 'code':
        // 裸露的行内元素，归到段落
        final t = child.text.trim();
        if (t.length > 20) {
          out.add(Block(kind: BlockKind.paragraph, html: '<p>${child.outerHtml}</p>', text: t));
        }

      default:
        if (_hasBlockChild(child)) {
          _collectBlocks(child, out, base);
        } else {
          final t = child.text.trim();
          if (t.length > 40) {
            out.add(Block(kind: BlockKind.paragraph, html: '<p>${child.outerHtml}</p>', text: t));
          }
        }
    }
  }
}

bool _hasBlockChild(dom.Element el) {
  for (final c in el.children) {
    if (_blockTags.contains(c.localName)) return true;
  }
  return false;
}

void _addParagraph(dom.Element el, List<Block> out) {
  final t = el.text.trim();
  final imgs = el.querySelectorAll('img');
  final media = el.querySelectorAll('video, audio, iframe');

  // 只有图/视频的段落（<p><img …></p>、<div><video …></div> 都很常见），
  // 以前直接 return 会把媒体弄丢
  if (t.isEmpty) {
    _addImages(imgs, out);
    _addMediaBlocks(media, out);
    return;
  }

  // 图和一小段说明文字：先图后文，免得图被当成行内元素塞在奇怪的位置
  if (imgs.isNotEmpty && t.length < 30) {
    _addImages(imgs, out);
    _addMediaBlocks(media, out);
    final html = el.localName == 'p' ? el.outerHtml : '<p>${_inlineHtml(el)}</p>';
    out.add(Block(kind: BlockKind.paragraph, html: html, text: t));
    return;
  }

  if (t.length < 2) {
    _addImages(imgs, out);
    _addMediaBlocks(media, out);
    return;
  }
  final html = el.localName == 'p' ? el.outerHtml : '<p>${_inlineHtml(el)}</p>';
  out.add(Block(kind: BlockKind.paragraph, html: html, text: t));
}

/// 独立的 video / audio / iframe 单独成块，避免被当成空段落丢掉。
void _addMediaBlocks(Iterable<dom.Element> nodes, List<Block> out) {
  for (final el in nodes) {
    final tag = el.localName;
    if (tag != 'video' && tag != 'audio' && tag != 'iframe') continue;
    final html = el.outerHtml.trim();
    if (html.isEmpty) continue;
    out.add(Block(kind: BlockKind.video, html: html));
  }
}

void _addImages(List<dom.Element> imgs, List<Block> out) {
  for (final img in imgs) {
    final src = img.attributes['src'];
    if (src == null || src.isEmpty) continue;
    final alt = img.attributes['alt'] ?? '';
    out.add(Block(
      kind: BlockKind.image,
      html: '<img src="${_escape(src)}" alt="${_escape(alt)}"/>',
    ));
  }
}

String _inlineHtml(dom.Element el) {
  final buf = StringBuffer();
  for (final n in el.nodes) {
    if (n is dom.Text) {
      buf.write(_escape(n.text));
      continue;
    }
    if (n is! dom.Element) continue;
    if (_blockTags.contains(n.localName)) {
      buf.write(_inlineHtml(n));
      buf.write(' ');
    } else {
      buf.write(n.outerHtml);
    }
  }
  return buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}

List<Block> _dedupe(List<Block> blocks) {
  final out = <Block>[];
  for (final b in blocks) {
    if (b.kind == BlockKind.paragraph && b.text.trim().length < 2) continue;
    if (out.isNotEmpty &&
        out.last.kind == b.kind &&
        out.last.text == b.text &&
        out.last.html == b.html) {
      continue;
    }
    out.add(b);
  }
  // 图片块夹在两个同名图片之间时去重
  return out;
}

String _escape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
