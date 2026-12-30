import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'models.dart';

/// `<details>` / `<summary>` 这类可折叠结构的文字搬运。
///
/// 一块 details 里往往有摘要、链接、段落、代码等多个文本节点。把它们按顺序
/// 编成 `[[D0]] ... [[D1]] ...` 一次送翻，回来再按标记写回对应的文本节点；
/// 标签层级（details/summary/p/a/…）和公式、图片节点完全不动。
const _skipTags = {
  'script', 'style', 'noscript', 'textarea', 'code', 'pre', 'kbd', 'samp',
  'svg', 'math', 'select', 'option', 'input', 'button',
};

bool _skipElement(dom.Element el) {
  final tag = el.localName ?? '';
  if (_skipTags.contains(tag)) return true;
  if (tag.startsWith('mjx-')) return true;
  final cls = (el.attributes['class'] ?? '').toLowerCase();
  return cls.contains('modu-math') ||
      cls.contains('ztext-math') ||
      cls.contains('mathjax') ||
      cls.contains('katex');
}

List<dom.Text> _textNodes(dom.Node root) {
  final out = <dom.Text>[];
  void walk(dom.Node node) {
    if (node is dom.Text) {
      if (node.data.trim().isNotEmpty) out.add(node);
      return;
    }
    if (node is dom.Element && _skipElement(node)) return;
    for (final child in node.nodes.toList()) {
      walk(child);
    }
  }

  for (final child in root.nodes.toList()) {
    walk(child);
  }
  return out;
}

/// 生成详情块用于翻译的带标记文本。
String detailsSourceText(dom.Element details) {
  final nodes = _textNodes(details);
  if (nodes.isEmpty) return '';
  final buf = StringBuffer();
  for (var i = 0; i < nodes.length; i++) {
    final text = nodes[i].data.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) continue;
    if (buf.isNotEmpty) buf.write(' ');
    buf.write('[[D$i]] $text');
  }
  return buf.toString();
}

Map<int, String> _parseDetailsMarkers(String translated) {
  final out = <int, String>{};
  final re = RegExp(r'\[\[\s*D(\d+)\s*\]\]');
  int? last;
  var start = 0;
  for (final m in re.allMatches(translated)) {
    if (last != null) {
      out[last] = translated.substring(start, m.start).trim();
    }
    last = int.tryParse(m.group(1)!);
    start = m.end;
  }
  if (last != null) out[last] = translated.substring(start).trim();
  return out;
}

/// 把译文按 `[[Dn]]` 写回原 HTML 的文本节点，保留 details/summary 结构。
String restoreDetailsHtml(String html, String translated) {
  if (html.trim().isEmpty || translated.trim().isEmpty) return html;
  final Map<int, String> map;
  try {
    map = _parseDetailsMarkers(translated);
  } catch (_) {
    return html;
  }
  if (map.isEmpty) return html;

  dom.DocumentFragment frag;
  try {
    frag = html_parser.parseFragment(html);
  } catch (_) {
    return html;
  }
  dom.Element? details;
  for (final n in frag.nodes) {
    if (n is dom.Element && n.localName == 'details') {
      details = n;
      break;
    }
    if (n is dom.Element) {
      details = n.querySelector('details');
      if (details != null) break;
    }
  }
  if (details == null) return html;

  final nodes = _textNodes(details);
  for (var i = 0; i < nodes.length; i++) {
    final seg = map[i];
    if (seg == null || seg.isEmpty) continue;
    final orig = nodes[i].data;
    final lead = RegExp(r'^\s').hasMatch(orig) ? ' ' : '';
    final trail = RegExp(r'\s$').hasMatch(orig) ? ' ' : '';
    nodes[i].data = '$lead$seg$trail';
  }
  return details.outerHtml;
}

/// 旧版缓存里 `<details>` 可能被塞进 `<p>`（比如 `div.toc` 被当成段落）。
/// 加载旧块时把它升级成 [BlockKind.details]，返回升级后的块和变动的下标。
class DetailsUpgrade {
  const DetailsUpgrade(this.blocks, this.changedIndexes, {required this.countChanged});
  final List<Block> blocks;
  final Set<int> changedIndexes;

  /// 块数量变了（下标整体错位，相关译文缓存要全部作废）
  final bool countChanged;
}

DetailsUpgrade upgradeLegacyDetails(List<Block> input) {
  final out = <Block>[];
  final changed = <int>{};
  var countChanged = false;

  for (var i = 0; i < input.length; i++) {
    final b = input[i];
    final hasDetailsTag = b.html.toLowerCase().contains('<details');
    if (!hasDetailsTag) {
      out.add(b);
      continue;
    }
    if (b.kind == BlockKind.details && b.text.contains('[[D')) {
      out.add(b);
      continue;
    }

    dom.DocumentFragment frag;
    try {
      frag = html_parser.parseFragment(b.html);
    } catch (_) {
      out.add(b);
      continue;
    }

    final emitted = <Block>[];
    final pending = <String>[];

    void flushPending() {
      if (pending.isEmpty) return;
      final html = pending.join();
      pending.clear();
      final text = html_parser.parseFragment(html).text?.trim() ?? '';
      if (text.isEmpty) return;
      emitted.add(Block(kind: BlockKind.paragraph, html: html, text: text));
    }

    void visitNode(dom.Node node) {
      if (node is dom.Text) {
        final t = node.data.trim();
        if (t.isNotEmpty) pending.add(_escapeHtmlText(node.data));
        return;
      }
      if (node is! dom.Element) return;
      if (node.localName == 'details') {
        flushPending();
        final txt = detailsSourceText(node);
        if (txt.isNotEmpty) {
          emitted.add(Block(kind: BlockKind.details, html: node.outerHtml, text: txt));
        }
        return;
      }
      // 元素里还嵌着 details 的，继续拆
      if (node.querySelector('details') != null) {
        for (final c in node.nodes.toList()) {
          visitNode(c);
        }
        return;
      }
      // 空壳 <p></p> 不要
      if ((node.localName == 'p' || node.localName == 'div') &&
          node.text.trim().isEmpty &&
          node.querySelector('img, video, iframe') == null) {
        return;
      }
      pending.add(node.outerHtml);
    }

    for (final n in frag.nodes.toList()) {
      visitNode(n);
    }
    flushPending();

    if (emitted.isEmpty) {
      out.add(b);
      continue;
    }
    if (emitted.length == 1 && emitted.first.kind == BlockKind.details) {
      out.add(emitted.first);
    } else {
      out.addAll(emitted);
    }
    changed.add(i);
    if (emitted.length != 1) countChanged = true;
  }

  if (changed.isEmpty) return DetailsUpgrade(input, changed, countChanged: false);
  return DetailsUpgrade(out, changed, countChanged: countChanged);
}

String _escapeHtmlText(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
