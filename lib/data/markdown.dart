import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as htmlp;

import 'math_markup.dart';
import 'models.dart';

/// HTML → Markdown。
///
/// 规则按 Defuddle（底层用 Turndown）的做法整理：标题、列表（含嵌套/任务列表）、
/// 表格、代码围栏（带语言）、图片（srcset 取最大、picture、懒加载）、figure 图注、
/// 引用、`<details>`、公式（`$...$` / `$$...$$`）、行内代码和链接。
/// 输出尽量是 CommonMark/GFM，Obsidian、微信读书、AI 摘要都能直接读。
String htmlToMarkdown(String html, {String? baseUrl}) {
  if (html.trim().isEmpty) return '';
  dom.Node fragment;
  try {
    fragment = htmlp.parseFragment(html);
  } catch (_) {
    return '';
  }
  return domToMarkdown(fragment, baseUrl: baseUrl);
}

String domToMarkdown(dom.Node root, {String? baseUrl}) {
  final renderer = _MarkdownRenderer(baseUrl);
  final out = renderer.renderChildren(root);
  return _normalizeMarkdown(out);
}

/// 把提取出来的 Block 列表转成 Markdown。适合复制正文 / 喂给模型 / 导出。
String blocksToMarkdown(List<Block> blocks, {String? baseUrl}) {
  final parts = <Block>[];
  final out = <String>[];
  for (final b in blocks) {
    final md = _blockMarkdown(b, baseUrl).trim();
    if (md.isEmpty) continue;
    parts.add(b);
    out.add(md);
  }
  final buf = StringBuffer();
  for (var i = 0; i < out.length; i++) {
    if (i > 0) {
      final prev = parts[i - 1].kind;
      final cur = parts[i].kind;
      buf.write(prev == BlockKind.list && cur == BlockKind.list ? '\n' : '\n\n');
    }
    buf.write(out[i]);
  }
  return buf.toString().trim();
}

String _blockMarkdown(Block b, String? baseUrl) {
  if (b.kind == BlockKind.divider) return '---';
  if (b.kind == BlockKind.image) {
    return htmlToMarkdown(b.html, baseUrl: baseUrl).trim();
  }
  final renderer = _MarkdownRenderer(baseUrl);
  dom.Node fragment;
  try {
    fragment = htmlp.parseFragment(b.html);
  } catch (_) {
    return b.text;
  }
  if (b.kind == BlockKind.list) {
    dom.Element? container;
    for (final n in fragment.nodes) {
      if (n is dom.Element) {
        container = n;
        break;
      }
    }
    if (container != null) {
      final mk = container.querySelector('.mk');
      final marker = (mk?.text ?? '').trim();
      mk?.remove();
      final content = _normalizeMarkdown(renderer.renderChildren(container));
      final mdMarker = (marker == '•' || marker == '·' || marker.isEmpty)
          ? '- '
          : '$marker ';
      if (content.contains('\n')) {
        final pad = ' ' * mdMarker.length;
        final lines = content.split('\n');
        return '$mdMarker${lines.first}${lines.skip(1).map((l) => l.trim().isEmpty ? '' : '\n$pad$l').join()}';
      }
      return '$mdMarker$content';
    }
  }
  return _normalizeMarkdown(renderer.renderChildren(fragment));
}

String _normalizeMarkdown(String input) {
  // 统一换行、去掉行尾空白（保留两个空格硬换行）、压缩多余空行
  final lines = input.replaceAll('\r\n', '\n').split('\n');
  final out = <String>[];
  var blank = 0;
  for (var line in lines) {
    final hardBreak = line.endsWith('  ');
    line = hardBreak ? line.replaceFirst(RegExp(r'\s+$'), '  ') : line.trimRight();
    if (line.trim().isEmpty) {
      blank++;
      if (blank > 1) continue;
      out.add('');
    } else {
      blank = 0;
      out.add(line);
    }
  }
  while (out.isNotEmpty && out.first.isEmpty) {
    out.removeAt(0);
  }
  while (out.isNotEmpty && out.last.isEmpty) {
    out.removeLast();
  }
  return out.join('\n');
}

class _MarkdownRenderer {
  _MarkdownRenderer(this.baseUrl);

  final String? baseUrl;
  final Map<dom.Element, String> _imgCache = {};

  String renderChildren(dom.Node node) {
    final buf = StringBuffer();
    for (final child in node.nodes) {
      buf.write(_render(child));
    }
    return buf.toString();
  }

  String _render(dom.Node node) {
    if (node is dom.Text) {
      final data = node.data.replaceAll(RegExp(r'[ \t\r\n]+'), ' ');
      return _escapeText(data);
    }
    if (node is! dom.Element) return '';
    final tag = node.localName ?? '';

    switch (tag) {
      case 'script' || 'style' || 'noscript' || 'template' || 'head':
        return '';

      case 'br':
        return '\u0000';

      case 'hr':
        return '\n\n---\n\n';

      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        final level = int.tryParse(tag.substring(1)) ?? 1;
        final text = _inlineContent(node).trim();
        if (text.isEmpty) return '';
        return '\n\n${'#' * level} $text\n\n';

      case 'p':
        final only = _onlyMathChild(node);
        if (only != null) return _renderMath(only);
        final text = _inlineContent(node).trim();
        if (text.isEmpty) return _renderEmptyParagraphMedia(node);
        return '\n\n$text\n\n';

      case 'blockquote':
        return _renderBlockquote(node);

      case 'pre':
        return _renderCodeBlock(node);

      case 'ul' || 'ol':
        return '\n\n${_renderList(node, '')}\n';

      case 'li':
        return _renderListItem(node, '');

      case 'table':
        return _renderTable(node);

      case 'figure':
        return _renderFigure(node);

      case 'figcaption':
        final text = _inlineContent(node).trim();
        return text.isEmpty ? '' : '\n\n$text\n\n';

      case 'details':
        return _renderDetails(node);

      case 'summary':
        return _inlineContent(node).trim();

      case 'img':
        return _renderImage(node);

      case 'picture':
        final img = node.querySelector('img');
        return img == null ? '' : _renderImage(img);

      case 'a':
        return _renderLink(node);

      case 'strong' || 'b':
        return _wrapInline(node, '**');

      case 'em' || 'i':
        return _wrapInline(node, '*');

      case 'del' || 's' || 'strike':
        return _wrapInline(node, '~~');

      case 'mark':
        return _wrapInline(node, '==');

      case 'code':
        return _renderCodeSpan(node);

      case 'math':
        return _renderMath(node);

      case 'span':
        if (isMathElement(node)) return _renderMath(node);
        return renderChildren(node);

      case 'sup' || 'sub':
        final content = _inlineContent(node).trim();
        if (content.isEmpty) return '';
        return '<$tag>$content</$tag>';

      case 'video' || 'audio' || 'iframe' || 'svg':
        return _renderRawMedia(node);

      case 'dl':
        return _renderDefinitionList(node);

      case 'dt' || 'dd':
        return renderChildren(node);

      case 'input':
        return '';

      case 'button':
        return renderChildren(node);

      case 'div' || 'section' || 'article' || 'main' || 'header' || 'footer' ||
            'aside' || 'center' || 'address' || 'fieldset' || 'form':
        return _renderContainer(node);

      default:
        return _renderContainer(node);
    }
  }

  String _inlineContent(dom.Element el) {
    // 行内内容：块级子元素会被压成空格分隔（表格单元格、标题里常见）
    final raw = renderChildren(el);
    return raw
        .replaceAll(RegExp(r'[ \t]*\n+[ \t]*'), ' ')
        .replaceAll(RegExp(r' {2,}'), ' ')
        .replaceAll('\u0000', '  \n');
  }

  /// 段落里只有公式（尤其是行间公式）时按公式本身输出，别被行内折叠压成一行。
  dom.Element? _onlyMathChild(dom.Element p) {
    dom.Element? math;
    for (final n in p.nodes) {
      if (n is dom.Text) {
        if (n.data.trim().isEmpty) continue;
        return null;
      }
      if (n is dom.Element) {
        if (math != null) return null;
        if (isMathElement(n) || n.localName == 'math') {
          math = n;
          continue;
        }
        // 有些站点公式外面再包一层 span
        final inner = n.querySelector('.modu-math');
        if (inner != null && n.text.trim() == inner.text.trim()) {
          if (math != null) return null;
          math = inner;
          continue;
        }
        return null;
      }
    }
    return math;
  }

  String _renderEmptyParagraphMedia(dom.Element p) {
    final buf = StringBuffer();
    for (final img in p.querySelectorAll('img')) {
      buf.write('\n\n${_renderImage(img)}\n\n');
    }
    return buf.toString();
  }

  String _renderContainer(dom.Element el) {
    if (_hasBlockChild(el)) {
      return renderChildren(el);
    }
    final content = _inlineContent(el).trim();
    if (content.isEmpty) {
      // 可能里面只有图片等媒体
      final media = StringBuffer();
      for (final img in el.querySelectorAll('img')) {
        media.write('\n\n${_renderImage(img)}\n\n');
      }
      return media.toString();
    }
    return '\n\n$content\n\n';
  }

  bool _hasBlockChild(dom.Element el) {
    for (final c in el.children) {
      if (const {
        'p', 'div', 'section', 'article', 'main', 'ul', 'ol', 'pre',
        'blockquote', 'table', 'figure', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
        'details', 'hr', 'dl', 'header', 'footer', 'aside',
      }.contains(c.localName)) {
        return true;
      }
      if (_hasBlockChild(c)) return true;
    }
    return false;
  }

  String _wrapInline(dom.Element el, String marker) {
    final inner = _inlineContent(el).trim();
    if (inner.isEmpty) return '';
    return '$marker$inner$marker';
  }

  String _renderBlockquote(dom.Element el) {
    final inner = _normalizeMarkdown(renderChildren(el)).trim();
    if (inner.isEmpty) return '';
    final lines = inner.split('\n').map((l) => l.trim().isEmpty ? '>' : '> $l').join('\n');
    return '\n\n$lines\n\n';
  }

  String _renderCodeBlock(dom.Element pre) {
    final codeEl = pre.querySelector('code');
    final source = (codeEl ?? pre).text.replaceAll('\r\n', '\n').trim();
    if (source.isEmpty) return '';
    var language = '';
    for (final el in [?codeEl, pre]) {
      language = (el.attributes['data-lang'] ??
              el.attributes['data-language'] ??
              el.attributes['language'] ??
              '')
          .trim();
      if (language.isNotEmpty) break;
      final cls = el.attributes['class'] ?? '';
      final m = RegExp(r'(?:language|lang|brush|syntax)-([a-zA-Z0-9_+#.-]+)')
          .firstMatch(cls);
      if (m != null) {
        language = m.group(1)!;
        break;
      }
    }
    language = language.split(RegExp(r'\s+')).first.replaceAll('`', '');
    final fenceLen = source
            .split('\n')
            .map((line) => _longestRun(line, '`'))
            .fold<int>(0, (a, b) => a > b ? a : b) +
        1;
    final fence = '`' * (fenceLen < 3 ? 3 : fenceLen);
    return '\n\n$fence$language\n$source\n$fence\n\n';
  }

  String _renderCodeSpan(dom.Element el) {
    final text = el.text.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim();
    if (text.isEmpty) return '';
    final len = _longestRun(text, '`') + 1;
    final fence = '`' * (len < 1 ? 1 : len);
    return '$fence $text $fence';
  }

  int _longestRun(String s, String ch) {
    var max = 0;
    var cur = 0;
    for (var i = 0; i < s.length; i++) {
      if (s[i] == ch) {
        cur++;
        if (cur > max) max = cur;
      } else {
        cur = 0;
      }
    }
    return max;
  }

  String _renderImage(dom.Element img) {
    final cached = _imgCache[img];
    if (cached != null) return cached;
    final alt = _escapeInline((img.attributes['alt'] ?? '').replaceAll(RegExp(r'\s+'), ' '));
    final src = _bestImageSrc(img);
    String result;
    if (src == null || src.isEmpty) {
      result = alt;
    } else {
      final title = _formatTitle(img.attributes['title']);
      result = '![$alt](${_formatDestination(src)}$title)';
    }
    _imgCache[img] = result;
    return result;
  }

  String? _bestImageSrc(dom.Element img) {
    for (final attr in const [
      'data-src', 'data-original', 'data-lazy-src', 'data-url', 'src',
    ]) {
      final v = (img.attributes[attr] ?? '').trim();
      if (v.isNotEmpty && !_isDangerous(v) && !_isPlaceholder(v)) {
        // srcset 有更大图时后文覆盖
        if (attr == 'src') break;
        final picked = _bestSrcset(img.attributes['srcset'] ?? img.attributes['data-srcset'] ?? '');
        if (picked != null) return picked;
        return _resolveUrl(v);
      }
    }
    final picked = _bestSrcset(
        img.attributes['srcset'] ?? img.attributes['data-srcset'] ?? '');
    if (picked != null) return _resolveUrl(picked);
    final src = (img.attributes['src'] ?? '').trim();
    if (src.isEmpty || _isDangerous(src) || _isPlaceholder(src)) return null;
    return _resolveUrl(src);
  }

  String? _bestSrcset(String srcset) {
    if (srcset.trim().isEmpty) return null;
    final tokens = srcset.trim().split(RegExp(r'\s+'));
    String best = '';
    var bestWidth = -1;
    var parts = <String>[];
    void flush(int width) {
      if (parts.isEmpty) return;
      var url = parts.join(' ').trim();
      if (url.startsWith(',')) url = url.substring(1).trim();
      if (url.isNotEmpty && width >= bestWidth) {
        bestWidth = width;
        best = url;
      }
    }

    for (final token in tokens) {
      final w = RegExp(r'^(\d+)w,?$').firstMatch(token);
      if (w != null) {
        flush(int.parse(w.group(1)!));
        parts = [];
        continue;
      }
      if (RegExp(r'^\d+(?:\.\d+)?x,?$').hasMatch(token)) {
        parts = [];
        continue;
      }
      parts.add(token);
    }
    if (best.isEmpty && parts.isNotEmpty) {
      best = parts.join(' ').trim().replaceAll(RegExp(r',$'), '');
    }
    if (best.isEmpty) return null;
    return best;
  }

  bool _isPlaceholder(String url) {
    final v = url.trim().toLowerCase();
    return v.startsWith('data:') && !v.startsWith('data:image/svg+xml');
  }

  bool _isDangerous(String url) {
    final v = url.trim().toLowerCase();
    return v.startsWith('javascript:') ||
        v.startsWith('vbscript:') ||
        v.startsWith('data:text/html');
  }

  String _renderLink(dom.Element a) {
    final inner = _inlineContent(a).trim();
    final href = (a.attributes['href'] ?? '').trim();
    if (href.isEmpty || _isDangerous(href)) return inner;
    if (href.startsWith('#') && inner.isEmpty) return '';
    final dest = _formatDestination(_resolveUrl(href) ?? href);
    if (dest.isEmpty) return inner;
    // 只包图片的链接：[![alt](src)](href)
    if (inner.startsWith('![') && inner.endsWith(')')) {
      return '[$inner]($dest${_formatTitle(a.attributes['title'])})';
    }
    if (inner.isEmpty) return '';
    return '[$inner]($dest${_formatTitle(a.attributes['title'])})';
  }

  String _formatTitle(String? title) {
    if (title == null || title.trim().isEmpty) return '';
    final t = title.replaceAll(RegExp(r'[\r\n]+'), ' ').replaceAll('"', r'\"');
    return ' "$t"';
  }

  String _formatDestination(String url) {
    var out = url.trim();
    if (out.contains(RegExp(r'\s'))) {
      out = '<${out.replaceAll('<', '%3C').replaceAll('>', '%3E')}>';
    } else {
      out = out.replaceAll('(', r'\(').replaceAll(')', r'\)');
    }
    return out;
  }

  String? _resolveUrl(String url) {
    final u = url.trim();
    if (u.isEmpty) return null;
    if (u.startsWith('#')) return u;
    final parsed = Uri.tryParse(u);
    if (parsed == null) return u;
    if (parsed.hasScheme) return u;
    final base = baseUrl == null ? null : Uri.tryParse(baseUrl!);
    if (base == null) return u;
    try {
      return base.resolveUri(parsed).toString();
    } catch (_) {
      return u;
    }
  }

  String _renderList(dom.Element el, String indent) {
    final ordered = el.localName == 'ol';
    final start = int.tryParse(el.attributes['start'] ?? '1') ?? 1;
    final items = el.children.where((c) => c.localName == 'li').toList();
    final buf = StringBuffer();
    for (var i = 0; i < items.length; i++) {
      final marker = ordered ? '${start + i}. ' : '- ';
      buf.write(_renderListItem(items[i], indent, marker: marker));
    }
    return buf.toString();
  }

  String _renderListItem(dom.Element li, String indent, {String? marker}) {
    final m = marker ?? '- ';
    final task = _leadingCheckbox(li);
    final taskPrefix = task == null ? '' : (task ? '[x] ' : '[ ] ');

    final buf = StringBuffer();
    final nested = <dom.Element>[];
    final inlineParts = StringBuffer();
    for (final child in li.nodes) {
      if (child is dom.Element && (child.localName == 'ul' || child.localName == 'ol')) {
        nested.add(child);
        continue;
      }
      if (child is dom.Element && child.localName == 'input') {
        continue;
      }
      if (child is dom.Element && child.localName == 'p') {
        final t = _inlineContent(child).trim();
        if (t.isNotEmpty) {
          if (inlineParts.isNotEmpty) inlineParts.write('\n\n');
          inlineParts.write(t);
        }
        continue;
      }
      inlineParts.write(_render(child));
    }

    var content = _normalizeMarkdown(inlineParts.toString()).trim();
    // 段落之间保留空行，续行缩进对齐 marker
    final pad = '$indent${' ' * m.length}';
    if (content.isEmpty) {
      buf.write('$indent$m$taskPrefix\n');
    } else {
      final lines = content.split('\n');
      buf.write('$indent$m$taskPrefix${lines.first}');
      for (final line in lines.skip(1)) {
        if (line.trim().isEmpty) {
          buf.write('\n');
        } else {
          buf.write('\n$pad$line');
        }
      }
      buf.write('\n');
    }
    for (final list in nested) {
      buf.write(_renderList(list, '$indent${' ' * m.length}'));
    }
    return buf.toString();
  }

  bool? _leadingCheckbox(dom.Element li) {
    dom.Element? current = li;
    for (var depth = 0; depth < 2; depth++) {
      dom.Node? first;
      for (final n in current!.nodes) {
        if (n is dom.Text && n.data.trim().isEmpty) continue;
        first = n;
        break;
      }
      if (first is! dom.Element) return null;
      if (first.localName == 'input') {
        if ((first.attributes['type'] ?? '').toLowerCase() != 'checkbox') return null;
        return first.attributes.containsKey('checked');
      }
      if (first.localName != 'p') return null;
      current = first;
    }
    return null;
  }

  String _renderTable(dom.Element table) {
    // 表格里再套表格 / 公式表：按普通容器处理，避免拍平成错误列
    if (table.querySelector('table') != null) {
      return _renderContainer(table);
    }
    final rows = <dom.Element>[];
    for (final tr in table.querySelectorAll('tr')) {
      var p = tr.parent;
      var inNested = false;
      while (p != null) {
        if (p.localName == 'table' && p != table) {
          inNested = true;
          break;
        }
        p = p.parent;
      }
      if (!inNested) rows.add(tr);
    }
    if (rows.isEmpty) return _renderContainer(table);

    final renderedRows = <List<String>>[];
    for (final tr in rows) {
      final cells = tr.children
          .where((c) => c.localName == 'td' || c.localName == 'th')
          .toList();
      if (cells.isEmpty) continue;
      final row = <String>[];
      for (final cell in cells) {
        var content = _inlineContent(cell).trim();
        content = content
            .replaceAll(RegExp(r'\s*\n+\s*'), '<br>')
            .replaceAll('|', r'\|');
        row.add(content);
      }
      renderedRows.add(row);
    }
    if (renderedRows.isEmpty) return _renderContainer(table);

    final columns = renderedRows
        .map((r) => r.length)
        .fold<int>(0, (a, b) => a > b ? a : b);
    String formatRow(List<String> cells) {
      final padded = [...cells];
      while (padded.length < columns) {
        padded.add('');
      }
      return '| ${padded.join(' | ')} |';
    }

    final separator = '| ${List.filled(columns, '---').join(' | ')} |';
    final caption = table.querySelector('caption')?.text.trim() ?? '';
    final buf = StringBuffer();
    if (caption.isNotEmpty) {
      buf.write('**${_escapeInline(caption)}**\n\n');
    }
    buf.write(formatRow(renderedRows.first));
    buf.write('\n$separator');
    for (final row in renderedRows.skip(1)) {
      buf.write('\n${formatRow(row)}');
    }
    return '\n\n$buf\n\n';
  }

  String _renderFigure(dom.Element figure) {
    if (figure.querySelector('figure') != null) return renderChildren(figure);
    // figure 里如果还有 figcaption 之外的 <p>，说明是正文容器（Medium 的排版）
    final hasParagraphOutside = figure.querySelectorAll('p').any((p) {
      dom.Node? anc = p.parent;
      while (anc != null && anc != figure) {
        if (anc is dom.Element && anc.localName == 'figcaption') return false;
        anc = anc is dom.Element ? anc.parent : null;
      }
      return true;
    });
    if (hasParagraphOutside) return renderChildren(figure);

    final images = figure.querySelectorAll('img');
    if (images.isEmpty) return renderChildren(figure);
    final imageMd = <String>[];
    for (final img in images) {
      final rendered = _renderImage(img);
      if (rendered.isEmpty) continue;
      final href = _imageLinkHref(img, figure);
      if (href != null && href.isNotEmpty && !_isDangerous(href)) {
        imageMd.add('[$rendered](${_formatDestination(_resolveUrl(href) ?? href)})');
      } else {
        imageMd.add(rendered);
      }
    }
    final captionEl = figure.querySelector('figcaption');
    final caption = captionEl == null ? '' : _inlineContent(captionEl).trim();
    final buf = StringBuffer();
    if (imageMd.isNotEmpty) buf.write(imageMd.join('\n\n'));
    if (caption.isNotEmpty) {
      if (buf.isNotEmpty) buf.write('\n\n');
      buf.write(caption);
    }
    if (buf.isEmpty) return '';
    return '\n\n$buf\n\n';
  }

  String? _imageLinkHref(dom.Element img, dom.Element figure) {
    dom.Node? p = img.parent;
    while (p != null && p != figure) {
      if (p is dom.Element && p.localName == 'a') {
        return p.attributes['href'];
      }
      p = p is dom.Element ? p.parent : null;
    }
    return null;
  }

  String _renderDetails(dom.Element details) {
    final summary = details.querySelector('summary');
    final summaryMd = summary == null ? '' : _inlineContent(summary).trim();
    final buf = StringBuffer();
    for (final n in details.nodes) {
      if (n == summary) continue;
      buf.write(_render(n));
    }
    final body = _normalizeMarkdown(buf.toString()).trim();
    final head = summaryMd.isEmpty ? '<details>' : '<details>\n<summary>$summaryMd</summary>';
    final tail = summaryMd.isEmpty ? '' : '\n\n';
    if (body.isEmpty) return '\n\n$head\n</details>\n\n';
    return '\n\n$head$tail$body\n\n</details>\n\n';
  }

  String _renderMath(dom.Element el) {
    String? tex = el.attributes[kMathTexAttr] ?? el.attributes['data-latex'];
    var display = el.attributes[kMathDisplayAttr] == 'true' ||
        el.attributes[kMathDisplayAttr] == '1' ||
        el.attributes['display'] == 'block';
    if (tex == null || tex.trim().isEmpty) {
      for (final annotation in el.querySelectorAll('annotation')) {
        final enc = (annotation.attributes['encoding'] ?? '').toLowerCase();
        if (enc.contains('tex')) {
          tex = annotation.text.trim();
          break;
        }
      }
    }
    if (tex == null || tex.trim().isEmpty) {
      final text = el.text.trim();
      if (text.startsWith(r'$$') && text.endsWith(r'$$') && text.length > 4) {
        tex = text.substring(2, text.length - 2);
        display = true;
      } else if (text.startsWith(r'$') && text.endsWith(r'$') && text.length > 2) {
        tex = text.substring(1, text.length - 1);
      } else if (text.startsWith(r'\(') && text.endsWith(r'\)')) {
        tex = text.substring(2, text.length - 2);
      } else if (text.startsWith(r'\[') && text.endsWith(r'\]')) {
        tex = text.substring(2, text.length - 2);
        display = true;
      } else {
        tex = text;
      }
    }
    final t = tex.trim();
    if (t.isEmpty) return el.text;
    if (display) return '\n\n\$\$\n$t\n\$\$\n\n';
    return '\$$t\$';
  }

  String _renderRawMedia(dom.Element el) {
    if (el.localName == 'svg') return '';
    final outer = el.outerHtml;
    return '\n\n$outer\n\n';
  }

  String _renderDefinitionList(dom.Element dl) {
    final buf = StringBuffer();
    for (final child in dl.children) {
      if (child.localName == 'dt') {
        final t = _inlineContent(child).trim();
        if (t.isEmpty) continue;
        if (buf.isNotEmpty) buf.write('\n\n');
        buf.write('**$t**');
      } else if (child.localName == 'dd') {
        final t = _inlineContent(child).trim();
        if (t.isEmpty) continue;
        buf.write('\n: $t');
      }
    }
    return '\n\n${buf.toString()}\n\n';
  }

  String _escapeText(String text) {
    if (text.isEmpty) return text;
    var out = text.replaceAll('\\', r'\\');
    out = out.replaceAllMapped(RegExp(r'([*_~\[\]])'), (m) => '\\${m[1]}');
    out = out.replaceAllMapped(
      RegExp(r'<(?=[!?/]|[A-Za-z][A-Za-z0-9-]*(?:\s|/?>))'),
      (_) => r'\<',
    );
    return out;
  }

  String _escapeInline(String text) => _escapeText(text).replaceAll('\n', ' ');
}
