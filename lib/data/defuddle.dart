import 'dart:math' as math;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as htmlp;

import 'math_markup.dart';

/// Defuddle 风格的正文提取流水线（https://github.com/kepano/defuddle）。
///
/// 和原来的 readability.js 思路相比，这里补上了几件真正影响准确率的事：
/// 1. 先按常见正文容器选择器（.post-content / .markdown-body / article / main…）
///    选主容器，而不是只看哪段 `<p>` 打分最高；
/// 2. 显式删除隐藏元素（inline style / hidden / aria-hidden / Tailwind hidden）；
/// 3. 按 class/id 精确 + 模糊去噪，同时保护代码块、表格、公式、脚注、`<details>`；
/// 4. 按链接密度、导航词、卡片网格等打分删除内容容器里残留的非正文块；
/// 5. 标准化标题、图片（srcset / picture / 懒加载 / noscript）、代码块、布局表格；
/// 6. 提取结果太短时按 Defuddle 的重试策略逐级放宽，避免把短文章删空。
///
/// 输出仍是 DOM，由 readability.dart 切成 Block；Markdown 转换在 markdown.dart。

/// 正文容器候选，顺序即优先级（越靠前越像正文）
const entryPointSelectors = <String>[
  '#post',
  '.post-content',
  '.post-body',
  '.article-content',
  '#article-content',
  '.js-article-content',
  '.article_post',
  '.article-wrapper',
  '.entry-content',
  '.content-article',
  '.instapaper_body',
  '.post',
  '.markdown-body',
  'article',
  '[role="article"]',
  'main',
  '[role="main"]',
  '.article-body',
  '#content',
  'body',
];

const _blockSelectors = 'div, section, article, main, aside, header, footer, nav';

const _contentIndicators = [
  'admonition', 'article', 'content', 'entry', 'image', 'img', 'font',
  'figure', 'figcaption', 'pre', 'main', 'post', 'story', 'table',
];

const _navigationIndicators = [
  'advertisement', 'all rights reserved', 'banner', 'cookie', 'comments',
  'copyright', 'follow me', 'follow us', 'footer', 'header', 'homepage',
  'login', 'menu', 'more articles', 'more like this', 'most read', 'nav',
  'navigation', 'newsletter', 'popular', 'privacy', 'recommended', 'register',
  'related', 'responses', 'share', 'sidebar', 'sign in', 'sign up', 'signup',
  'social', 'sponsored', 'subscribe', 'terms', 'trending',
  // 中文站常见的非正文标题/按钮词
  '相关阅读', '相关推荐', '相关文章', '延伸阅读', '推荐阅读', '猜你喜欢',
  '更多文章', '热门文章', '最新文章', '分享到', '评论区', '发表评论',
  '登录', '注册', '订阅', '广告', '版权所有', '返回顶部',
];

final _navigationHeadingPattern = RegExp(
  _navigationIndicators
      .map((s) => RegExp.escape(s).replaceAll(r'\ ', r'\s+'))
      .join('|'),
  caseSensitive: false,
);

final _contentDatePattern = RegExp(
  r'\b(?:(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+\d{1,2},?\s+\d{4}'
  r'|\d{1,2}(?:st|nd|rd|th)?\s+(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*,?\s+\d{4}'
  r'|\d{4}[-/年]\d{1,2}[-/月]\d{1,2})\b',
  caseSensitive: false,
);
final _contentAuthorPattern = RegExp(
  r'\b(?:by|written by|author:)\s+[A-Za-z\s]+\b|作者[:：]|文\s*/?\s*[^\s，,。]{1,20}',
  caseSensitive: false,
);
final _socialProfilePattern = RegExp(
  r'linkedin\.com/(in|company)/|twitter\.com/(?!intent\b)\w|x\.com/(?!intent\b)\w|'
  r'facebook\.com/(?!share\b)\w|instagram\.com/\w|threads\.net/\w|mastodon\.\w',
  caseSensitive: false,
);
final _bylinePattern = RegExp(r'\bBy\s+[A-Z]|作者[:：]|文\s*/');
final _datePattern = RegExp(
  r'(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+\d{1,2}'
  r'|\d{1,2}(?:st|nd|rd|th)?\s+(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*'
  r'|\d{4}[-/年]\d{1,2}[-/月]\d{1,2}',
  caseSensitive: false,
);

const _nonContentPatterns = [
  'advert', 'ad-', 'ads', 'banner', 'cookie', 'copyright', 'footer', 'header',
  'homepage', 'menu', 'nav', 'newsletter', 'popular', 'privacy', 'recommended',
  'related', 'rights', 'share', 'sidebar', 'social', 'sponsored', 'subscribe',
  'terms', 'trending', 'widget',
];

/// 精确匹配（标签/class/id/role）就直接删的噪声
const _exactQueries = <String>[
  'nav',
  'footer',
  'form',
  'select',
  'textarea',
  'dialog',
  '.sidebar',
  '.Sidebar',
  '#sidebar',
  '#Sidebar',
  '#side-bar',
  '#secondary',
  '#sitesub',
  '.navigation',
  '#navigation',
  '[role="navigation"]',
  '[role="dialog"]',
  '[role="alertdialog"]',
  '[role="complementary"]',
  '[role="listbox"]',
  '[role="option"]',
  '.menu',
  '.pagination',
  '.pager',
  '[class*="pagination"]',
  '.breadcrumb',
  '.breadcrumbs',
  '.share',
  '.social-share',
  '.share-buttons',
  '.article-share',
  '.article--share',
  '.article-tools',
  '.related',
  '.related-posts',
  '.related-articles',
  '.recommended',
  '.recommend',
  '.comments',
  '#comments',
  '#comment',
  '.comment-list',
  '.comment-form',
  '.comment-respond',
  '.comment-box',
  '.newsletter',
  '#newsletter',
  '.subscribe',
  '.advertisement',
  '.advert',
  '.ads',
  '.sponsor',
  '.promo',
  '.cookie-banner',
  '.cookie-notice',
  '#banner',
  '.logo',
  '#logo',
  '.author-bio',
  '.author-box',
  '.author-info',
  '.author-card',
  '.entry-meta',
  '.post-meta',
  '.article-meta',
  '.article-header',
  '.article-title',
  '.article-tags',
  '.article-category',
  '.article-date',
  '.byline',
  '.meta',
  '.tags',
  '#tags',
  '.copyright',
  '#copyright',
  '.noprint',
  '.back-to-top',
  '.read-more',
  '.post-navigation',
  '.article-nav',
  '.outbrain',
  '.taboola',
  '.disqus',
  '.modal',
  '.overlay',
  '.popup',
  '.toolbar',
  '.widget',
  '.widget-area',
  '.site-header',
  '.site-footer',
  '.site-nav',
  '.main-menu',
  '.toc',
  '.Toc',
  '#toc',
  '.gutter',
  'svg[data-icon]',
  '[data-testid="load-more-posts"] + div',
  'table.infobox',
];

/// 模糊匹配 class / id / data-* 的噪声词（Defuddle PARTIAL_SELECTORS 的常用子集）
const _partialTokens = <String>[
  'a-statement', 'access-wall', 'actioncall', 'adcontainer', 'addcomment',
  'addtoany', 'advert', 'adlayout', 'ad-tldr', 'ad-placement', 'adplacehold',
  'ads-container', '_ad_', 'adunit', 'after_content', 'after_main_article',
  'afterpost', 'allterms', 'alert-box', '_archive', 'around-the-web',
  'article-author', 'article-badges', 'article-banner', 'article-bottom',
  'article-card', 'article-citation', 'article-continues', 'article__copy',
  'article-date', 'article__info', 'article-info', 'article-meta',
  'article__meta', 'articlename', 'article-subject', 'article-snippet',
  'article-separator', 'article-share', 'article-tags', 'articletitle',
  'article-title', 'article-topics', 'article-actions', 'articlewell',
  'associated-people', 'author-bio', 'author-box', 'author-info',
  'author_info', 'authorm', 'author-mini-bio', 'author-name', 'avatar',
  'back-to-top', 'backlink_container', 'backlinks-section', 'bio-block',
  'biobox', 'blog-pager', 'bookmark-', '-bookmark', 'bottominfo', 'bottomnav',
  'bottom-of-article', 'bottom-wrapper', 'brand-bar', 'breadcrumb',
  'brdcrumb', 'cookie-banner', 'cookie-consent', 'copyright', 'comment',
  'commentbox', 'comment-button', 'commentcomp', 'comment-content',
  'comment-count', 'comment-form', 'comment-number', 'comment-respond',
  'comment-thread', 'comment-wrap', 'comments', 'disqus', 'entry-meta',
  'entry-footer', 'entry-header', 'entry-tags', 'footer', 'header',
  'infinite-scroll', 'load-more', 'loading', 'menu', 'modal', 'nav',
  'navigation', 'newsletter', 'overlay', 'pagination', 'pager', 'popup',
  'popup-', 'post-meta', 'post-navigation', 'post-tags', 'post-share',
  'post-author', 'post-footer', 'related', 'related-posts', 'related-articles',
  'recommend', 'recommended', 'respond', 'search-form', 'share',
  'share-buttons', 'sidebar', 'signup', 'site-footer', 'site-header',
  'site-nav', 'social', 'sponsored', 'subscribe', 'taboola', 'outbrain',
  'tag-list', 'tags', 'toolbar', 'trending', 'widget', 'widget-area',
  'newsletter-signup', 'newsletter-box', 'subscribe-box', 'read-more',
  'backtotop', 'no-print', 'noprint', 'skip-link', 'screen-reader-text',
  'sr-only', 'visually-hidden', 'sns', 'social-share', 'social-links',
  'weixin', 'wechat', 'qrcode', 'donate', 'reward', 'copyright-notice',
];

final _hiddenStyleRe = RegExp(
  r'(?:^|;\s*)(?:display\s*:\s*none|visibility\s*:\s*hidden|opacity\s*:\s*0)(?:\s*;|\s*$)',
  caseSensitive: false,
);

const _responsiveShowTokens = {
  'block', 'flex', 'grid', 'inline', 'inline-block', 'inline-flex', 'table',
  'table-cell', 'contents',
};

/// 粗略的「词数」：英文按空格分词，中日韩按字计。用于比例阈值，不追求与 JS 版逐字一致。
int defuddleWordCount(String text) {
  var count = 0;
  var inWord = false;
  for (final rune in text.runes) {
    final isCjk = (rune >= 0x3040 && rune <= 0x30ff) ||
        (rune >= 0x3400 && rune <= 0x9fff) ||
        (rune >= 0xf900 && rune <= 0xfaff) ||
        (rune >= 0xac00 && rune <= 0xd7af);
    if (isCjk) {
      count++;
      inWord = false;
      continue;
    }
    final isWordChar = (rune >= 0x30 && rune <= 0x39) ||
        (rune >= 0x41 && rune <= 0x5a) ||
        (rune >= 0x61 && rune <= 0x7a) ||
        rune == 0x5f;
    if (isWordChar) {
      if (!inWord) count++;
      inWord = true;
    } else {
      inWord = false;
    }
  }
  return count;
}

String _className(dom.Element el) => el.attributes['class'] ?? '';

String _lowerClass(dom.Element el) => _className(el).toLowerCase();

bool _hasAncestor(dom.Element el, bool Function(dom.Element) test, [dom.Element? stop]) {
  dom.Element? p = el.parent;
  while (p != null && p != stop) {
    if (test(p)) return true;
    p = p.parent;
  }
  return false;
}

bool _insidePreOrCode(dom.Element el) =>
    _hasAncestor(el, (p) {
      final t = p.localName;
      return t == 'pre' || t == 'code';
    });

bool _isTableCellOrRow(dom.Element el) {
  final t = el.localName;
  return t == 'tr' || t == 'td' || t == 'th';
}

bool _containsMath(dom.Element el) {
  if (isMathElement(el)) return true;
  if (el.localName == 'math') return true;
  if (el.querySelector('math, [data-mathml], .katex-mathml, .$kMathClass') != null) {
    return true;
  }
  final cls = _lowerClass(el);
  return cls.contains('katex') || cls.contains('mathjax');
}

bool containsMathElement(dom.Element el) => _containsMath(el);

const _mathSelector = 'math, [data-mathml], .katex-mathml, .$kMathClass, mjx-container, '
    '.MathJax, .katex, [class*="mathjax"], [class*="MathJax"]';

/// 一次查询把命中元素及其所有祖先收进集合，后续判断「是否包含某类节点」变成 O(1)。
/// 大页面逐元素 querySelector 是 O(n²)，内嵌浏览器抓下来的页面往往有几万个节点。
Set<dom.Element> _ancestorSet(dom.Element root, String selector) {
  final set = <dom.Element>{};
  List<dom.Element> hits;
  try {
    hits = root.querySelectorAll(selector);
  } catch (_) {
    return set;
  }
  for (final hit in hits) {
    dom.Node? node = hit;
    while (node != null) {
      if (node is dom.Element) set.add(node);
      if (node == root) break;
      node = node.parentNode;
    }
  }
  return set;
}

Set<dom.Element> _footnoteAncestorSet(dom.Element root) {
  final set = <dom.Element>{};
  for (final sel in const ['div', 'section', 'aside', 'ol', 'ul']) {
    for (final el in root.querySelectorAll(sel)) {
      if (!_isFootnoteList(el)) continue;
      dom.Node? node = el;
      while (node != null) {
        if (node is dom.Element) set.add(node);
        if (node == root) break;
        node = node.parentNode;
      }
    }
  }
  return set;
}

/// 把元素本身去掉，但保留它的子节点（等价于 JS 的 replaceWith(...childNodes)）
void unwrapElement(dom.Element el) {
  final parent = el.parent;
  if (parent == null) return;
  for (final child in el.nodes.toList()) {
    parent.insertBefore(child, el);
  }
  el.remove();
}

dom.Element _renameElement(dom.Element el, String tag) {
  final next = dom.Element.tag(tag);
  for (final entry in el.attributes.entries) {
    next.attributes[entry.key.toString()] = entry.value;
  }
  for (final child in el.nodes.toList()) {
    next.append(child);
  }
  el.replaceWith(next);
  return next;
}

int _elementTextLength(dom.Element el) => el.text.trim().length;

String _normalizeSpace(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

// ---------------------------------------------------------------------------
// 候选选择（ContentScorer）
// ---------------------------------------------------------------------------

/// 页面里挑选主内容容器。对应 Defuddle.findMainContent。
dom.Element? pickMainContent(dom.Document doc) {
  final candidates = <({dom.Element element, double score, int selectorIndex})>[];

  // 一次遍历给所有候选元素定优先级，避免 20 个选择器各扫一遍大文档
  for (final el in doc.querySelectorAll('*')) {
    final index = _entryPointIndex(el);
    if (index == null) continue;
    var score = (entryPointSelectors.length - index) * 40.0;
    score += _scoreElement(el);
    candidates.add((element: el, score: score, selectorIndex: index));
  }

  if (candidates.isEmpty) return _findContentByScoring(doc);

  candidates.sort((a, b) => b.score.compareTo(a.score));
  final top = candidates.first;
  final body = doc.body;
  if (candidates.length == 1 && top.element.localName == 'body' && body != null) {
    final cell = _findTableBasedContent(doc);
    if (cell != null) return cell;
  }

  // 父容器和子容器都命中时，如果子容器优先级更高（更具体）且正文足够，
  // 并且父容器里没有多个同选择器子节点（列表页），就选子容器。
  var best = top;
  for (var i = 1; i < candidates.length; i++) {
    final child = candidates[i];
    if (child.selectorIndex < best.selectorIndex &&
        _contains(best.element, child.element) &&
        defuddleWordCount(child.element.text) > 50) {
      final siblingsAtSameIndex = candidates
          .where((c) =>
              c.selectorIndex == child.selectorIndex &&
              _contains(top.element, c.element))
          .length;
      if (siblingsAtSameIndex > 1) continue;
      best = child;
    }
  }
  return best.element;
}

int? _entryPointIndex(dom.Element el) {
  final tag = el.localName;
  final id = (el.attributes['id'] ?? '').toLowerCase();
  final role = (el.attributes['role'] ?? '').toLowerCase();
  final cls = _lowerClass(el);
  Set<String>? tokens;
  bool hasClass(String name) {
    tokens ??= cls.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toSet();
    return tokens!.contains(name);
  }

  if (id == 'post') return 0;
  if (hasClass('post-content')) return 1;
  if (hasClass('post-body')) return 2;
  if (hasClass('article-content')) return 3;
  if (id == 'article-content') return 4;
  if (hasClass('js-article-content')) return 5;
  if (hasClass('article_post')) return 6;
  if (hasClass('article-wrapper')) return 7;
  if (hasClass('entry-content')) return 8;
  if (hasClass('content-article')) return 9;
  if (hasClass('instapaper_body')) return 10;
  if (hasClass('post')) return 11;
  if (hasClass('markdown-body')) return 12;
  if (tag == 'article') return 13;
  if (role == 'article') return 14;
  if (tag == 'main') return 15;
  if (role == 'main') return 16;
  if (hasClass('article-body')) return 17;
  if (id == 'content') return 18;
  if (tag == 'body') return 19;
  return null;
}

bool _contains(dom.Element parent, dom.Element child) {
  dom.Node? node = child;
  while (node != null) {
    if (node == parent) return true;
    node = node.parentNode;
  }
  return false;
}

double _scoreElement(dom.Element element) {
  final text = element.text;
  final words = defuddleWordCount(text);
  var score = words.toDouble();

  final paragraphs = element.getElementsByTagName('p').length;
  score += paragraphs * 10;
  score += _countChar(text, ',') + _countChar(text, '，');

  final images = element.getElementsByTagName('img').length;
  final imageDensity = images / (words == 0 ? 1 : words);
  score -= imageDensity * 3;

  final style = (element.attributes['style'] ?? '').toLowerCase();
  final align = (element.attributes['align'] ?? '').toLowerCase();
  if (style.contains('float: right') ||
      style.contains('text-align: right') ||
      align == 'right') {
    score += 5;
  }

  if (_contentDatePattern.hasMatch(text)) score += 10;
  if (_contentAuthorPattern.hasMatch(text)) score += 10;

  final cls = _lowerClass(element);
  if (cls.contains('content') || cls.contains('article') || cls.contains('post')) {
    score += 15;
  }

  if (element.querySelector(
          'sup[id^="fnref"], a[href^="#fn"], .footnote, .footnotes, [role="doc-endnotes"]') !=
      null) {
    score += 10;
  }

  score -= element.getElementsByTagName('table').length * 5;

  final linkElements = element.getElementsByTagName('a');
  var linkTextLength = 0;
  for (final a in linkElements) {
    linkTextLength += a.text.length;
  }
  final textLength = math.max(text.length, 1);
  final linkDensity = math.min(linkTextLength / textLength, 0.5);
  score *= 1 - linkDensity;
  return score;
}

dom.Element? _findContentByScoring(dom.Document doc) {
  dom.Element? best;
  var bestScore = 0.0;
  for (final el in doc.querySelectorAll(_blockSelectors)) {
    final score = _scoreElement(el);
    if (score > bestScore) {
      bestScore = score;
      best = el;
    }
  }
  return best;
}

dom.Element? _findTableBasedContent(dom.Document doc) {
  final tables = doc.getElementsByTagName('table');
  final hasTableLayout = tables.any((table) {
    final width = int.tryParse(table.attributes['width'] ?? '0') ?? 0;
    final style = (table.attributes['style'] ?? '').toLowerCase();
    final cls = _lowerClass(table);
    final widthMatch = RegExp(r'width\s*:\s*(\d+)px').firstMatch(style);
    if (width > 400 ||
        (widthMatch != null && int.parse(widthMatch.group(1)!) > 400) ||
        (table.attributes['align'] ?? '').toLowerCase() == 'center' ||
        cls.contains('content') ||
        cls.contains('article')) {
      return true;
    }
    for (final row in table.getElementsByTagName('tr')) {
      final cells = row.children.where((c) => c.localName == 'td').toList();
      if (cells.length >= 2 && cells.any((c) => c.attributes['width'] != null)) {
        return true;
      }
    }
    return false;
  });
  if (!hasTableLayout) return null;

  final cells = doc.getElementsByTagName('td');
  dom.Element? best;
  var bestScore = 0.0;
  for (final cell in cells) {
    final score = _scoreElement(cell);
    if (score > bestScore) {
      bestScore = score;
      best = cell;
    }
  }
  if (best == null || bestScore < 50) return null;
  final body = doc.body;
  if (body == null) return best;
  if (defuddleWordCount(best.text) * 2 < defuddleWordCount(body.text)) return null;
  return best;
}

int _countChar(String s, String ch) {
  var n = 0;
  var i = s.indexOf(ch);
  while (i != -1) {
    n++;
    i = s.indexOf(ch, i + 1);
  }
  return n;
}

// ---------------------------------------------------------------------------
// 预处理 / 去噪
// ---------------------------------------------------------------------------

/// 在选主容器前做的轻量准备：noscript 图片提升、懒加载图片属性归一化。
void prepareImages(dom.Document doc) {
  // <noscript><img></noscript>：解析里面的图片并插到 noscript 前面
  for (final ns in doc.querySelectorAll('noscript').toList()) {
    final parent = ns.parent;
    if (parent == null) continue;
    List<dom.Node> nodes;
    if (ns.querySelector('img') != null) {
      nodes = ns.nodes.toList();
    } else {
      try {
        nodes = htmlp.parseFragment(ns.text).nodes.toList();
      } catch (_) {
        nodes = const [];
      }
    }
    final hasImg = nodes.any((n) =>
        n is dom.Element &&
        (n.localName == 'img' || n.querySelector('img') != null));
    if (!hasImg) continue;
    for (final n in nodes) {
      parent.insertBefore(n, ns);
    }
    ns.remove();
  }
  final scope = doc.body ?? doc.documentElement;
  if (scope != null) normalizeImages(scope);
}

/// 懒加载属性 → src / srcset；`<picture><source>` 里挑分辨率最高的；srcset 取最大候选。
void normalizeImages(dom.Element root) {
  for (final picture in root.querySelectorAll('picture').toList()) {
    final img = picture.querySelector('img');
    if (img == null) continue;
    String? bestFromSources;
    var bestWidth = 0;
    for (final source in picture.querySelectorAll('source')) {
      final srcset = source.attributes['srcset'] ?? source.attributes['data-srcset'];
      if (srcset == null || srcset.trim().isEmpty) continue;
      final picked = _bestFromSrcset(srcset);
      if (picked != null && picked.width >= bestWidth) {
        bestWidth = picked.width;
        bestFromSources = picked.url;
        img.attributes['srcset'] = srcset;
      }
    }
    final imgSrcset = img.attributes['srcset'];
    if (imgSrcset != null && imgSrcset.trim().isNotEmpty) {
      final picked = _bestFromSrcset(imgSrcset);
      if (picked != null && picked.width > bestWidth) {
        bestWidth = picked.width;
        bestFromSources = picked.url;
      }
    }
    if (bestFromSources != null) img.attributes['src'] = bestFromSources;
    for (final source in picture.querySelectorAll('source').toList()) {
      source.remove();
    }
  }

  for (final img in root.querySelectorAll('img').toList()) {
    for (final pair in const [
      ['srcset', 'data-srcset'],
    ]) {
      final data = img.attributes[pair[1]];
      if (data != null && data.trim().isNotEmpty &&
          (img.attributes[pair[0]] == null ||
              (img.attributes[pair[0]] ?? '').trim().isEmpty)) {
        img.attributes[pair[0]] = data;
      }
    }

    const lazyAttrs = [
      'data-src', 'data-original', 'data-lazy-src', 'data-actualsrc',
      'data-url', 'data-src-large', 'data-hi-res', 'data-original-src',
      'data-lazyload', 'data-lazy',
    ];
    String? lazy;
    for (final attr in lazyAttrs) {
      final v = (img.attributes[attr] ?? '').trim();
      if (v.isNotEmpty && !_isDangerousUrl(v) && !_isPlaceholder(v)) {
        lazy = v;
        break;
      }
    }
    if (lazy != null) {
      final current = (img.attributes['src'] ?? '').trim();
      if (current.isEmpty || _isPlaceholder(current)) {
        img.attributes['src'] = lazy;
      }
    }
    for (final attr in lazyAttrs) {
      img.attributes.remove(attr);
    }

    final srcset = img.attributes['srcset'];
    if (srcset != null && srcset.trim().isNotEmpty) {
      final picked = _bestFromSrcset(srcset);
      if (picked != null && !_isDangerousUrl(picked.url)) {
        final current = (img.attributes['src'] ?? '').trim();
        if (current.isEmpty || _isPlaceholder(current) ||
            picked.width > _srcWidth(current)) {
          img.attributes['src'] = picked.url;
        }
      }
    }

    img.attributes.remove('loading');
    img.attributes.remove('data-ll-status');
    final cls = img.attributes['class'];
    if (cls != null) {
      final kept = cls
          .split(RegExp(r'\s+'))
          .where((c) => c.isNotEmpty && c != 'lazy' && c != 'lazyload')
          .join(' ');
      if (kept.isEmpty) {
        img.attributes.remove('class');
      } else {
        img.attributes['class'] = kept;
      }
    }
  }
}

bool _isPlaceholder(String url) {
  final v = url.trim().toLowerCase();
  return v.startsWith('data:') && !v.startsWith('data:image/svg+xml');
}

bool _isDangerousUrl(String url) {
  final v = url.trim().toLowerCase();
  return v.startsWith('javascript:') ||
      v.startsWith('vbscript:') ||
      v.startsWith('data:text/html');
}

int _srcWidth(String src) {
  final m = RegExp(r'[?&](?:w|width)=(\d+)').firstMatch(src);
  return m == null ? 0 : int.tryParse(m.group(1)!) ?? 0;
}

({String url, int width})? _bestFromSrcset(String srcset) {
  final tokens = srcset.trim().split(RegExp(r'\s+'));
  var bestUrl = '';
  var bestWidth = 0;
  var parts = <String>[];
  void flush(int width, List<String> urlParts) {
    if (urlParts.isEmpty) return;
    var url = urlParts.join(' ').trim();
    if (url.startsWith(',')) url = url.substring(1).trim();
    if (url.isEmpty) return;
    if (width >= bestWidth) {
      bestWidth = width;
      bestUrl = url;
    }
  }

  for (final token in tokens) {
    final w = RegExp(r'^(\d+)w,?$').firstMatch(token);
    if (w != null) {
      flush(int.parse(w.group(1)!), parts);
      parts = [];
      continue;
    }
    if (RegExp(r'^\d+(?:\.\d+)?x,?$').hasMatch(token)) {
      parts = [];
      continue;
    }
    parts.add(token);
  }
  if (bestUrl.isEmpty && parts.isNotEmpty) {
    var url = parts.join(' ').trim().replaceAll(RegExp(r',$'), '');
    if (url.isNotEmpty) {
      bestUrl = url;
      bestWidth = 0;
    }
  }
  if (bestUrl.isEmpty) return null;
  return (url: bestUrl, width: bestWidth);
}

/// 删除隐藏元素（inline style / hidden / aria-hidden / Tailwind hidden）。
void removeHiddenElements(dom.Element root) {
  final rootText = _elementTextLength(root);
  final mathAncestors = _ancestorSet(root, _mathSelector);
  final detailsAncestors = _ancestorSet(root, 'details');
  final toRemove = <dom.Element>[];
  for (final el in root.querySelectorAll('*')) {
    if (el.parent == null || el == root) continue;
    if (mathAncestors.contains(el)) continue;

    var remove = false;
    final style = el.attributes['style'] ?? '';
    if (_hiddenStyleRe.hasMatch(style)) remove = true;

    if (!remove && el.attributes.containsKey('hidden')) remove = true;

    if (!remove) {
      final aria = (el.attributes['aria-hidden'] ?? '').toLowerCase();
      if (aria == 'true') {
        final cls = _lowerClass(el);
        if (!cls.contains('math') && !cls.contains('paywall') && el.localName != 'svg') {
          remove = true;
        }
      }
    }

    if (!remove) {
      final rawClass = _className(el);
      if (rawClass.isNotEmpty) {
        final tokens = rawClass.split(RegExp(r'\s+'));
        final hasResponsiveShow =
            tokens.any((t) => _responsiveShowTokens.contains(t.split(':').last));
        if (!hasResponsiveShow) {
          for (final token in tokens) {
            if (token == 'hidden' || token == 'invisible') {
              remove = true;
              break;
            }
            if (token.contains('[')) continue;
            if ((token.endsWith(':hidden') || token.endsWith(':invisible')) &&
                !token.contains(':empty')) {
              remove = true;
              break;
            }
          }
        }
      }
    }

    // 可折叠块在阅读器里是可交互内容，不按隐藏处理
    if (remove && detailsAncestors.contains(el) && !_hiddenStyleRe.hasMatch(style)) {
      remove = false;
    }
    // 播放器常被放在 display:none 的容器里（等用户点播放/切 tab 才显示），
    // 隐藏清理不能把真正的 <video>/<audio> 连同源一起删掉
    if (remove && _hasPlayableMedia(el)) {
      remove = false;
    }
    // 绝不把整篇正文的容器当隐藏元素删掉
    if (remove && rootText > 0 && _elementTextLength(el) >= rootText * 0.8) {
      remove = false;
    }
    if (remove) toRemove.add(el);
  }
  for (final el in toRemove) {
    if (el.parent != null) el.remove();
  }
}

bool _hasPlayableMedia(dom.Element el) {
  final tag = el.localName;
  if (tag == 'video' || tag == 'audio') {
    if ((el.attributes['src'] ?? '').trim().isNotEmpty) return true;
    for (final s in el.querySelectorAll('source')) {
      if ((s.attributes['src'] ?? '').trim().isNotEmpty) return true;
    }
    return false;
  }
  return el.querySelector('video, audio') != null &&
      el.querySelector('video[src], video source[src], audio[src], audio source[src]') !=
          null;
}

/// Defuddle.removeBySelector：先精确按常见选择器删，再按 class/id 模糊删。
void removeBySelectors(dom.Element root, {bool removePartial = true}) {
  final rootText = _elementTextLength(root);
  final mathAncestors = _ancestorSet(root, _mathSelector);
  final detailsAncestors = _ancestorSet(root, 'details');
  final preAncestors = _ancestorSet(root, 'pre, code');
  final footnoteAncestors = _footnoteAncestorSet(root);
  final mediaAncestors = _ancestorSet(root, 'p, img, picture, video, pre, table, figure');
  final nestedContentAncestors = _ancestorSet(root, 'article, main');
  final toRemove = <dom.Element, String>{};

  List<dom.Element> exactHits;
  try {
    exactHits = root.querySelectorAll(_exactQueries.join(','));
  } catch (_) {
    final all = <dom.Element>{};
    for (final selector in _exactQueries) {
      try {
        all.addAll(root.querySelectorAll(selector));
      } catch (_) {}
    }
    exactHits = all.toList();
  }

  for (final el in exactHits) {
    if (el.parent == null || el == root) continue;
    final tag = el.localName ?? '';
    if (preAncestors.contains(el)) continue;
    if (_isTableCellOrRow(el)) continue;
    if (mathAncestors.contains(el)) continue;
    if (tag == 'aside' && _lowerClass(el).contains('callout')) continue;
    if (tag == 'header' || tag == 'footer') {
      if (el.querySelector('img, picture') != null) continue;
      if (tag == 'header' && el.querySelectorAll('p').length > 1) continue;
    }
    if (detailsAncestors.contains(el)) continue; // 保留可折叠目录
    if (footnoteAncestors.contains(el)) continue;
    if (nestedContentAncestors.contains(el) && el.localName != 'article' && el.localName != 'main') {
      continue;
    }
    if (rootText > 0 &&
        _elementTextLength(el) >= rootText * 0.6 &&
        mediaAncestors.contains(el)) {
      // 只保护「带段落等正文特征」的容器；纯导航大容器照删
      if (el.querySelector('p') != null) continue;
    }
    // 按钮：含媒体只取媒体；行内按钮解包保留文字；其余删除
    if (tag == 'button') {
      final media = el.querySelectorAll('img, picture, video');
      if (media.isNotEmpty && el.parent != null) {
        for (final m in media) {
          el.parent!.insertBefore(m, el);
        }
        el.remove();
        continue;
      }
      if (_hasAncestor(el, (p) => const {
            'p', 'li', 'td', 'th', 'span', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6'
          }.contains(p.localName))) {
        unwrapElement(el);
        continue;
      }
    }
    toRemove[el] = 'exact';
  }

  if (removePartial) {
    final preOnlyAncestors = _ancestorSet(root, 'pre');
    for (final el in root.querySelectorAll('*')) {
      if (el.parent == null || el == root) continue;
      if (toRemove.containsKey(el)) continue;
      if (preAncestors.contains(el)) continue;
      if (preOnlyAncestors.contains(el)) continue;
      if (_isTableCellOrRow(el)) continue;
      if (mathAncestors.contains(el)) continue;
      if (detailsAncestors.contains(el)) continue;
      if (footnoteAncestors.contains(el)) continue;
      final tag = el.localName ?? '';
      final isHeading = RegExp(r'^h[1-6]$').hasMatch(tag);
      final cls = _lowerClass(el).replaceAll(RegExp(r'\[[^\]]*\]'), '');
      final attrParts = <String>[
        cls,
        (el.attributes['data-component'] ?? '').toLowerCase(),
        (el.attributes['data-test'] ?? '').toLowerCase(),
        (el.attributes['data-testid'] ?? '').toLowerCase(),
        (el.attributes['data-test-id'] ?? '').toLowerCase(),
        (el.attributes['data-qa'] ?? '').toLowerCase(),
        (el.attributes['data-cy'] ?? '').toLowerCase(),
      ];
      final attrs = attrParts.join(' ').trim();
      final skipId = isHeading ||
          (_isInlineTag(tag) && _hasAncestor(el, (p) => p.localName == 'p' || p.localName == 'li'));
      final rawId = skipId ? '' : (el.attributes['id'] ?? '').toLowerCase();
      if (attrs.isEmpty && rawId.isEmpty) continue;

      final attrsMatch = attrs.isNotEmpty && _matchesPartialToken(attrs);
      final idHasDelimiter = rawId.isNotEmpty && RegExp(r'[\s_\-:.]').hasMatch(rawId);
      final idMatch = rawId.isNotEmpty &&
          (idHasDelimiter ? _matchesPartialToken(rawId) : _partialTokens.contains(rawId));
      if (!attrsMatch && !idMatch) continue;

      // 保护：正文容器、包含 article/main/details/公式的节点、占正文大半的包装层
      if (nestedContentAncestors.contains(el) &&
          el.localName != 'article' &&
          el.localName != 'main') {
        continue;
      }
      if (_looksLikeContentContainer(cls)) continue;
      if (rootText > 0 &&
          _elementTextLength(el) >= rootText * 0.5 &&
          mediaAncestors.contains(el)) {
        continue;
      }
      toRemove[el] = 'partial';
    }
  }

  for (final el in toRemove.keys) {
    if (el.parent == null) continue;
    // 祖先已经删了就不用再删
    if (_hasAncestor(el, (p) => toRemove.containsKey(p))) continue;
    el.remove();
  }
}

bool _isInlineTag(String tag) => const {
      'a', 'abbr', 'b', 'bdi', 'bdo', 'cite', 'code', 'data', 'del', 'dfn',
      'em', 'i', 'ins', 'kbd', 'mark', 'q', 's', 'samp', 'small', 'span',
      'strong', 'sub', 'sup', 'time', 'u', 'var',
    }.contains(tag);

bool _matchesPartialToken(String haystack) {
  for (final token in _partialTokens) {
    if (haystack.contains(token)) return true;
  }
  return false;
}

bool _looksLikeContentContainer(String cls) {
  if (cls.isEmpty) return false;
  for (final token in const [
    'rich-content', 'rich-text', 'post-content', 'entry-content',
    'article-content', 'article-body', 'article__body', 'article__content',
    'markdown-body', 'main-content', 'page-content', 'content-body',
    'post-body', 'article-post', 'entry-body', 'prose',
  ]) {
    if (cls.contains(token)) return true;
  }
  return false;
}

bool _isFootnoteList(dom.Element el) {
  final cls = _lowerClass(el);
  final id = (el.attributes['id'] ?? '').toLowerCase();
  return cls.contains('footnote') ||
      cls.contains('endnote') ||
      cls.contains('reference-list') ||
      id == 'footnotes' ||
      id == 'endnotes';
}

/// Defuddle.ContentScorer.scoreAndRemove：删除主容器里残留的非正文块。
void removeLowScoringBlocks(dom.Element root) {
  final rootText = _elementTextLength(root);
  final mathAncestors = _ancestorSet(root, _mathSelector);
  final detailsAncestors = _ancestorSet(root, 'details');
  final preAncestors = _ancestorSet(root, 'pre, code');
  final cellAncestors = _ancestorSet(root, 'td, th');
  final footnoteAncestors = _footnoteAncestorSet(root);
  final mediaAncestors = _ancestorSet(root, 'pre, table, figure, picture');
  final toRemove = <dom.Element>{};
  for (final el in root.querySelectorAll(_blockSelectors).toList()) {
    if (el.parent == null || el == root) continue;
    if (preAncestors.contains(el)) continue;
    if (cellAncestors.contains(el)) continue;
    if (mathAncestors.contains(el)) continue;
    if (detailsAncestors.contains(el)) continue;
    if (footnoteAncestors.contains(el)) continue;
    if (toRemove.contains(el)) continue;
    if (_isLikelyContent(el, mediaAncestors: mediaAncestors)) continue;
    final score = _scoreNonContentBlock(el);
    if (score < 0) {
      // 避免把整篇正文的包装层误删
      if (rootText > 0 && _elementTextLength(el) >= rootText * 0.6) continue;
      toRemove.add(el);
    }
  }
  for (final el in toRemove) {
    if (el.parent == null) continue;
    if (_hasAncestor(el, toRemove.contains)) continue;
    el.remove();
  }
}

bool _isLikelyContent(dom.Element element, {Set<dom.Element>? mediaAncestors}) {
  final role = (element.attributes['role'] ?? '').toLowerCase();
  if (role == 'article' || role == 'main' || role == 'contentinfo') return true;

  final cls = _lowerClass(element);
  final id = (element.attributes['id'] ?? '').toLowerCase();
  for (final indicator in _contentIndicators) {
    if (cls.contains(indicator) || id.contains(indicator)) return true;
  }

  if (mediaAncestors != null) {
    if (mediaAncestors.contains(element)) return true;
  } else if (element.querySelector('pre, table, figure, picture') != null) {
    return true;
  }

  final text = element.text;
  final words = defuddleWordCount(text);

  // 只包了一个标题的容器是章节标题，不是组件
  final headingChild = element.querySelector('h1, h2, h3, h4, h5, h6');
  if (headingChild != null) {
    final headingText = headingChild.text.trim();
    if (headingText.isNotEmpty && headingText == text.trim()) {
      final lower = headingText.toLowerCase();
      final isToc = RegExp(r'^(table of )?contents$|^on this page$|^目录$|^本文目录$',
              caseSensitive: false)
          .hasMatch(headingText);
      if (!_navigationHeadingPattern.hasMatch(lower) && !isToc) return true;
    }
  }

  if (words < 1000) {
    final headings = element.querySelectorAll('h1, h2, h3, h4, h5, h6');
    var hasNavHeading = false;
    var hasTitleHeading = false;
    for (final h in headings) {
      final ht = _normalizeSpace(h.text).toLowerCase();
      if (_navigationHeadingPattern.hasMatch(ht)) {
        hasNavHeading = true;
      } else if (ht.isNotEmpty && h.localName == 'h1') {
        hasTitleHeading = true;
      }
    }
    if (hasTitleHeading) hasNavHeading = false;
    if (hasNavHeading) {
      if (words < 200) return false;
      final links = element.getElementsByTagName('a').length;
      if (links / (words == 0 ? 1 : words) > 0.2) return false;
    }
  }

  if (_isCardGrid(element, words)) return false;

  if (words < 80) {
    for (final a in element.getElementsByTagName('a')) {
      if (_socialProfilePattern.hasMatch((a.attributes['href'] ?? '').toLowerCase())) {
        return false;
      }
    }
  }

  final paragraphs = element.getElementsByTagName('p').length;
  final listItems = element.getElementsByTagName('li').length;
  final contentBlocks = paragraphs + listItems;
  if (words > 50 && contentBlocks > 1) return true;
  if (words > 100) return true;
  if (words > 30 && contentBlocks > 0) return true;
  if (words >= 10 && RegExp(r'[.?!。？！]').hasMatch(text)) {
    final links = element.getElementsByTagName('a').length;
    if (links / words < 0.1) return true;
  }
  return false;
}

double _scoreNonContentBlock(dom.Element element) {
  if (_isFootnoteList(element)) return 0;
  final text = element.text;
  final words = defuddleWordCount(text);
  if (words < 3) return 0;

  var score = 0.0;
  score += _countChar(text, ',') + _countChar(text, '，');
  final lower = text.toLowerCase();
  var indicators = 0;
  for (final indicator in _navigationIndicators) {
    if (lower.contains(indicator)) indicators++;
  }
  score -= indicators * 10;

  final links = element.getElementsByTagName('a');
  final linkDensity = links.length / (words == 0 ? 1 : words);
  if (linkDensity > 0.5) score -= 15;

  if (links.length > 1 && words < 80) {
    var linkTextLength = 0;
    for (final a in links) {
      linkTextLength += a.text.length;
    }
    if (text.isNotEmpty && linkTextLength / text.length > 0.8) score -= 15;
  }

  final lists = element.getElementsByTagName('ul').length +
      element.getElementsByTagName('ol').length;
  if (lists > 0 && links.length > lists * 3) score -= 10;

  if (words < 80) {
    for (final a in links) {
      if (_socialProfilePattern.hasMatch((a.attributes['href'] ?? '').toLowerCase())) {
        score -= 15;
        break;
      }
    }
  }

  if (words < 15 && _bylinePattern.hasMatch(text) && _datePattern.hasMatch(text)) {
    score -= 10;
  }
  if (_isCardGrid(element, words)) score -= 15;

  final cls = _lowerClass(element);
  final id = (element.attributes['id'] ?? '').toLowerCase();
  for (final pattern in _nonContentPatterns) {
    if (cls.contains(pattern) || id.contains(pattern)) score -= 8;
  }
  return score;
}

bool _isCardGrid(dom.Element element, int words) {
  if (words < 3 || words >= 500) return false;
  final headings = element.querySelectorAll('h2, h3, h4');
  if (headings.length < 3) return false;
  if (element.querySelectorAll('img').length < 2) return false;
  var headingWords = 0;
  for (final h in headings) {
    headingWords += defuddleWordCount(h.text);
  }
  final prosePerHeading = (words - headingWords) / headings.length;
  return prosePerHeading < 20;
}

// ---------------------------------------------------------------------------
// 内容模式删除（read time / boilerplate / 相关文章标题）
// ---------------------------------------------------------------------------

final _boilerplatePatterns = <RegExp>[
  RegExp(r'^This (?:article|story|piece) (?:appeared|was published|originally appeared) in\b', caseSensitive: false),
  RegExp(r'^A version of this (?:article|story) (?:appeared|was published) in\b', caseSensitive: false),
  RegExp(r'^Originally (?:published|appeared) (?:in|on|at)\b', caseSensitive: false),
  RegExp(r'^Any re-?use permitted\b', caseSensitive: false),
  RegExp(r'^©\s*(?:Copyright\s+)?\d{4}', caseSensitive: false),
  RegExp(r'^Comments?$', caseSensitive: false),
  RegExp(r'^Leave a (?:comment|reply)$', caseSensitive: false),
  RegExp(r'^Loading\.{3}$'),
  RegExp(r'^Affiliate links\b.*\b(?:earn|commission)', caseSensitive: false),
  RegExp(r'\bRead our Comment Policy\b', caseSensitive: false),
  RegExp(r'^Thank you for (?:being part of|joining) our community\b', caseSensitive: false),
  RegExp(r'^本文(?:首发|原载|转载|来自)', caseSensitive: false),
  RegExp(r'^原文(?:链接|地址)', caseSensitive: false),
  RegExp(r'^(?:版权|著作权)所有', caseSensitive: false),
  RegExp(r'^相关(?:阅读|推荐|文章)', caseSensitive: false),
  RegExp(r'^(?:分享|转发)(?:到|至)', caseSensitive: false),
  RegExp(r'^(?:点个?赞|在看|关注我们)', caseSensitive: false),
];

final _readTimeRe = RegExp(
  r'^\s*(?:\d+\s*min(?:ute)?s?\s+read|(?:read(?:ing)?\s+time)\s*:?\s*\d+\s*min(?:ute)?s?'
  r'|(?:阅读|读完)(?:大约|约|需|需要)?\s*\d+\s*分钟(?:\s*阅读)?)\s*$',
  caseSensitive: false,
);
final _socialCounterRe = RegExp(
  r'^\s*\d+\s*(?:Likes?|Comments?|Shares?|Retweets?|Reposts?|Restacks?)\s*$',
  caseSensitive: false,
);
final _dateOnlyRe = RegExp(
  r'^\s*(?:\d{4}[-/年.]\d{1,2}[-/月.]\d{1,2}日?'
  r'|(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+\d{1,2},?\s+\d{4}'
  r'|\d{1,2}\s+(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+\d{4})\s*$',
  caseSensitive: false,
);
final _relatedHeadingRe = RegExp(
  r'^(?:related (?:posts?|articles?|content|stories|reads?|reading)|'
  r'you (?:might|may|could) (?:also )?(?:like|enjoy|be interested in)|'
  r'read (?:next|more|also)|further reading|see also|more (?:from .*|from|articles?|posts?|like this)|'
  r'related|recommended|'
  r'相关(?:阅读|推荐|文章|链接|内容)?|延伸阅读|推荐阅读|猜你喜欢|'
  r'更多(?:文章|内容|精彩)|热门(?:文章|推荐)|精彩推荐)\s*[:：]?$',
  caseSensitive: false,
);

void removeByContentPatterns(dom.Element root, {String title = '', String url = ''}) {
  if (_elementTextLength(root) == 0) return;
  final mathAncestors = _ancestorSet(root, _mathSelector);
  final mediaAncestors = _ancestorSet(root, 'img, video, iframe, pre, table, details, form');
  final linkAncestors = _ancestorSet(root, 'a');
  for (final el in root.querySelectorAll('p, div, span, section, aside, li, figure').toList()) {
    if (el.parent == null || el == root) continue;
    final raw = el.text.trim();
    if (raw.isEmpty || raw.length > 400) continue;
    if (mediaAncestors.contains(el)) continue;
    if (mathAncestors.contains(el)) continue;
    final text = _normalizeSpace(raw);
    final words = defuddleWordCount(text);

    var remove = false;
    if (_readTimeRe.hasMatch(text)) remove = true;
    if (!remove && _socialCounterRe.hasMatch(text)) remove = true;
    if (!remove && _dateOnlyRe.hasMatch(text) && !linkAncestors.contains(el)) {
      remove = true;
    }
    if (!remove && words <= 20) {
      for (final re in _boilerplatePatterns) {
        if (re.hasMatch(text)) {
          remove = true;
          break;
        }
      }
    }
    if (!remove && words <= 12) {
      final lower = text.toLowerCase();
      if (lower == 'pinned' || text == '置顶' || text == '目录') remove = true;
      if (RegExp(r'^(?:share|follow|authors?|written\s+by|分享|作者|关注)$',
              caseSensitive: false)
          .hasMatch(text)) {
        remove = true;
      }
    }
    if (remove) {
      // 只删叶子/小块，别把带多段的容器一起删了
      if (el.querySelector('p, div, section') != null &&
          _elementTextLength(el) > text.length) {
        continue;
      }
      el.remove();
    }
  }

  // 文末的「相关阅读 / Related articles」整节：确认后面没有成段正文再删
  for (final h in root.querySelectorAll('h1, h2, h3, h4, h5, h6').toList()) {
    if (h.parent == null) continue;
    final text = _normalizeSpace(h.text);
    if (!_relatedHeadingRe.hasMatch(text)) continue;
    var hasProseAfter = false;
    var sib = h.nextElementSibling;
    while (sib != null) {
      if (defuddleWordCount(sib.text) >= 40 &&
          sib.querySelector('p, article') != null) {
        hasProseAfter = true;
        break;
      }
      sib = sib.nextElementSibling;
    }
    if (hasProseAfter) continue;
    var victim = h.nextElementSibling;
    while (victim != null) {
      final next = victim.nextElementSibling;
      if (victim.attributes['id'] == 'footnotes') break;
      victim.remove();
      victim = next;
    }
    h.remove();
  }
}

// ---------------------------------------------------------------------------
// 标准化（Defuddle.standardizeContent 的核心部分）
// ---------------------------------------------------------------------------

void standardizeContent(dom.Element root, {String title = ''}) {
  _removeComments(root);
  _standardizeHeadings(root, title);
  _standardizeCodeBlocks(root);
  _unwrapLayoutTables(root);
  _convertRoleElements(root);
  _standardizeSpaces(root);
  _removeEmptyElements(root);
}

void _removeComments(dom.Node node) {
  for (final child in node.nodes.toList()) {
    if (child is dom.Comment) {
      child.remove();
      continue;
    }
    if (child is dom.Element) _removeComments(child);
  }
}

void _standardizeSpaces(dom.Element root) {
  // 去掉 <wbr>，它只影响换行提示
  for (final el in root.querySelectorAll('wbr').toList()) {
    el.remove();
  }
  // 压缩连续空白文本节点，但别碰 pre/code/textarea
  void walk(dom.Node node, {bool preserve = false}) {
    for (final child in node.nodes.toList()) {
      if (child is dom.Text) {
        if (preserve) continue;
        final data = child.data;
        if (data.contains(RegExp(r'[ \t\r\n]+'))) {
          child.data = data.replaceAll(RegExp(r'[ \t\r\n]+'), ' ');
        }
        continue;
      }
      if (child is dom.Element) {
        final t = child.localName;
        walk(child, preserve: preserve || t == 'pre' || t == 'code' || t == 'textarea');
      }
    }
  }

  walk(root);
}

void _standardizeHeadings(dom.Element root, String title) {
  final cleanTitle = _normalizeSpace(title).toLowerCase();
  var removedTitleHeading = false;

  for (final el in root.querySelectorAll('h1, h2, h3, h4, h5, h6').toList()) {
    if (el.parent == null) continue;
    // 去掉标题里的永久链接/锚点/按钮
    for (final a in el.querySelectorAll('a').toList()) {
      if (_isPermalinkAnchor(a)) {
        a.remove();
      } else {
        unwrapElement(a);
      }
    }
    for (final btn in el.querySelectorAll('button, .anchor, .permalink-widget').toList()) {
      btn.remove();
    }
    // 标题只保留文字、公式、脚注引用：其余内联包裹层压平
    _flattenHeading(el);
    final text = _normalizeSpace(el.text);
    if (text.isEmpty) {
      el.remove();
      continue;
    }

    if (!removedTitleHeading && (el.localName == 'h1' || el.localName == 'h2')) {
      if (cleanTitle.isNotEmpty && _headingsMatch(text, title)) {
        el.remove();
        removedTitleHeading = true;
        continue;
      }
    }
    if (el.localName == 'h1') {
      _renameElement(el, 'h2');
    }
  }
}

bool _headingsMatch(String heading, String title) {
  String norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[\s\-–—|·:：]+|[\s\-–—|·:：]+$'), '')
      .trim();
  final a = norm(heading);
  final b = norm(title);
  if (a.isEmpty || b.isEmpty) return false;
  return a == b;
}

bool _isPermalinkAnchor(dom.Element a) {
  final cls = _lowerClass(a);
  if (cls.contains('footnote-backref')) return false;
  final href = (a.attributes['href'] ?? '').trim();
  final title = (a.attributes['title'] ?? '').toLowerCase();
  final text = a.text.trim();
  if (href.startsWith('#')) return true;
  if (title.contains('permalink')) return true;
  if (cls.contains('permalink') ||
      cls.contains('heading-anchor') ||
      cls.contains('anchor-link')) {
    return true;
  }
  if (RegExp(r'^[#¶§🔗\uFEFF]$').hasMatch(text)) return true;
  return false;
}

void _flattenHeading(dom.Element heading) {
  final keep = <dom.Node>[];

  void collect(dom.Node n) {
    if (n is dom.Text) {
      keep.add(n);
      return;
    }
    if (n is! dom.Element) return;
    final t = n.localName;
    if (t == 'math' ||
        isMathElement(n) ||
        (t == 'sup' && (n.attributes['id'] ?? '').startsWith('fnref')) ||
        (t == 'a' && (n.attributes['href'] ?? '').startsWith('#fn'))) {
      keep.add(n);
    } else if (t == 'br') {
      keep.add(dom.Text(' '));
    } else {
      for (final c in n.nodes.toList()) {
        collect(c);
      }
    }
  }

  for (final child in heading.nodes.toList()) {
    collect(child);
  }

  heading.nodes.clear();
  for (final n in keep) {
    heading.append(n);
  }
  // 修剪首尾空白
  if (heading.nodes.isNotEmpty) {
    final first = heading.nodes.first;
    final last = heading.nodes.last;
    if (first is dom.Text) first.data = first.data.trimLeft();
    if (last is dom.Text) last.data = last.data.trimRight();
  }
}

void _standardizeCodeBlocks(dom.Element root) {
  for (final pre in root.querySelectorAll('pre').toList()) {
    if (pre.parent == null) continue;
    if (_insidePreOrCode(pre)) continue;
    // 去掉代码块里的复制/全屏按钮和标题栏
    for (final btn in pre.querySelectorAll('button').toList()) {
      btn.remove();
    }
    for (final el in pre.querySelectorAll('*').toList()) {
      final cls = _lowerClass(el);
      if (cls.contains('line-number') ||
          cls.contains('linenos') ||
          cls.contains('line-numbers') ||
          cls.contains('gutter') ||
          cls.contains('copy-button') ||
          cls.contains('codeblock-button')) {
        if (el.localName == 'td' || el.localName == 'span' || el.localName == 'div') {
          el.remove();
        }
      }
    }
    for (final el in pre
        .querySelectorAll('div, span')
        .toList()) {
      if (el.parent == null) continue;
      final cls = _lowerClass(el);
      if (cls.contains('header') ||
          cls.contains('toolbar') ||
          cls.contains('titlebar') ||
          cls.contains('title-bar')) {
        if (el.querySelector('[data-line], .line, pre') != null) continue;
        if (defuddleWordCount(el.text) <= 5) el.remove();
      }
    }

    // 语言：data-lang / class language-xxx 等
    String language = '';
    String detect(dom.Element el) {
      final dataLang = (el.attributes['data-lang'] ??
              el.attributes['data-language'] ??
              el.attributes['language'] ??
              '')
          .trim()
          .toLowerCase();
      if (dataLang.isNotEmpty && RegExp(r'^[a-z0-9_+#.-]+$').hasMatch(dataLang)) {
        return dataLang;
      }
      for (final token in _className(el).toLowerCase().split(RegExp(r'\s+'))) {
        if (token.isEmpty) continue;
        final m = RegExp(
          r'^(?:language|lang|brush|syntax|highlight)-([a-z0-9_+#.-]+)$',
        ).firstMatch(token);
        if (m != null) return m.group(1)!;
        final m2 = RegExp(r'^code-([a-z0-9_+#.-]+)$').firstMatch(token);
        if (m2 != null) return m2.group(1)!;
      }
      return '';
    }

    language = detect(pre);
    if (language.isEmpty) {
      final codeChild = pre.querySelector('code');
      if (codeChild != null) language = detect(codeChild);
    }

    // 提取代码文本；如果里面有行号表格，取主代码单元格文本
    dom.Element textSource = pre;
    final table = pre.querySelector('table');
    if (table != null) {
      final cells = table.querySelectorAll('td');
      dom.Element? widest;
      var widestLen = -1;
      for (final cell in cells) {
        final len = cell.text.length;
        if (len > widestLen) {
          widestLen = len;
          widest = cell;
        }
      }
      if (widest != null) textSource = widest;
    }
    var text = textSource.text.replaceAll('\r\n', '\n');
    // 去掉首尾多余空行，但保留缩进和内部空行
    text = text.replaceAll(RegExp(r'^\n+'), '').replaceAll(RegExp(r'\n+$'), '');
    if (text.trim().isEmpty) {
      pre.remove();
      continue;
    }

    // 重建为 <pre><code class="language-xxx">
    final code = dom.Element.tag('code');
    code.text = text;
    if (language.isNotEmpty) code.attributes['class'] = 'language-$language';
    pre.nodes.clear();
    pre.append(code);
    pre.attributes.remove('class');
    pre.attributes.remove('style');
    pre.attributes.remove('data-lang');
    pre.attributes.remove('data-language');
  }
}

void _unwrapLayoutTables(dom.Element root) {
  for (final table in root.querySelectorAll('table').toList()) {
    if (table.parent == null) continue;
    if (table.querySelector('pre') != null) continue;
    if (table.querySelector('th, thead, caption') != null) continue;
    final cells = table.querySelectorAll('td');
    if (cells.isEmpty || cells.length > 2) continue;
    final hasBlocks = cells.any((c) =>
        c.querySelector('p, div, h1, h2, h3, h4, h5, h6, ul, ol, blockquote') !=
        null);
    if (!hasBlocks) continue;
    final parent = table.parent;
    if (parent == null) continue;
    for (final cell in cells.toList()) {
      for (final child in cell.nodes.toList()) {
        parent.insertBefore(child, table);
      }
    }
    table.remove();
  }
}

void _convertRoleElements(dom.Element root) {
  for (final el in root.querySelectorAll('div[role="paragraph"]').toList()) {
    if (el.parent == null) continue;
    final p = dom.Element.tag('p');
    for (final child in el.nodes.toList()) {
      p.append(child);
    }
    el.replaceWith(p);
  }
}

void _removeEmptyElements(dom.Element root) {
  const removable = {
    'p', 'div', 'span', 'section', 'figure', 'blockquote', 'li', 'ul', 'ol',
    'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'article', 'main', 'aside', 'header',
    'footer',
  };
  const keepChildren = {
    'img', 'video', 'audio', 'iframe', 'pre', 'table', 'hr', 'br', 'details',
    'input', 'source', 'picture',
  };
  final all = root.querySelectorAll('*').toList();
  for (final el in all.reversed) {
    if (el.parent == null) continue;
    if (!removable.contains(el.localName)) continue;
    var empty = true;
    for (final child in el.nodes) {
      if (child is dom.Text) {
        if (child.data.trim().isNotEmpty) {
          empty = false;
          break;
        }
        continue;
      }
      if (child is dom.Element) {
        if (isMathElement(child) ||
            keepChildren.contains(child.localName) ||
            (child.localName != null && isMathElement(child))) {
          empty = false;
          break;
        }
        // 非空子元素（前面的倒序清理已经先处理过空子容器）
        var childHasContent = false;
        for (final g in child.nodes) {
          if (g is dom.Text && g.data.trim().isNotEmpty) {
            childHasContent = true;
            break;
          }
          if (g is dom.Element &&
              (keepChildren.contains(g.localName) || isMathElement(g))) {
            childHasContent = true;
            break;
          }
        }
        if (childHasContent || child.nodes.isNotEmpty) {
          empty = false;
          break;
        }
      }
    }
    if (empty) el.remove();
  }
}
