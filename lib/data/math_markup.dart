import 'package:html/dom.dart' as dom;

/// 正文里的数学公式统一标记成一个 span，提取、缓存和渲染都认它。
///
/// 原始 HTML 里的公式形态很杂：
/// - 知乎：`<span class="ztext-math" data-tex="...">`
/// - MathJax：`<mjx-container>` / `.MathJax` + MathML annotation 或 SVG
/// - KaTeX：`.katex` / `.katex-display` + `annotation[encoding="application/x-tex"]`
/// - MediaWiki：`.mwe-math-element` 里的 `<math alttext="...">`
/// - 普通 Markdown 残留：文本里的 `$...$`、`$$...$$`、`\(...\)`、`\[...\]`
///
/// 统一成 `<span class="modu-math" data-tex="..." data-display="true|false">`，
/// 渲染层再交给 flutter_math_fork；同时 span 的文本内容保留 `$...$` / `$$...$$`，
/// 这样切块、翻译、摘要和 WebView 兜底都不会把公式弄丢。
const String kMathClass = 'modu-math';
const String kMathTexAttr = 'data-tex';
const String kMathDisplayAttr = 'data-display';

bool isMathElement(dom.Element el) =>
    el.classes.contains(kMathClass) ||
    el.attributes['class']?.split(RegExp(r'\s+')).contains(kMathClass) == true;

String? mathTexOf(dom.Element el) => el.attributes[kMathTexAttr];

bool mathIsDisplay(dom.Element el) =>
    el.attributes[kMathDisplayAttr] == 'true' || el.attributes[kMathDisplayAttr] == '1';

String mathTokenText(String tex, {required bool display}) =>
    display ? '\$\$$tex\$\$' : '\$$tex\$';

dom.Element buildMathElement(String tex, {required bool display}) {
  final el = dom.Element.tag('span');
  el.attributes['class'] = kMathClass;
  el.attributes[kMathTexAttr] = tex.trim();
  el.attributes[kMathDisplayAttr] = display ? 'true' : 'false';
  el.nodes.add(dom.Text(mathTokenText(tex.trim(), display: display)));
  return el;
}

/// 解析文本里的 LaTeX 定界符，返回文本 / 行内公式 / 行间公式的分段。
class MathSegment {
  const MathSegment.text(this.text) : tex = null, display = false;
  const MathSegment.math(this.tex, {this.display = false}) : text = null;

  final String? text;
  final String? tex;
  final bool display;
}

const _mathSelector =
    '.ztext-math, [data-tex], [data-latex], .mwe-math-element, mjx-container, '
    '.MathJax, .katex-display, .katex, math, script[type^="math/tex"], '
    'img.latex, img[src*="equation?tex="], img[src*="equation?latex="]';

const _skipMathTextTags = {
  'code', 'pre', 'script', 'style', 'textarea', 'kbd', 'samp',
  'svg', 'math', 'noscript', 'option',
};

/// 把文档里的公式（元素形态 + 文本定界符）统一成 [kMathClass] 标记。
void normalizeMath(dom.Document doc) {
  _normalizeMathElements(doc);
  _normalizeMathText(doc);
}

void _normalizeMathElements(dom.Document doc) {
  final candidates = doc.querySelectorAll(_mathSelector).toList();
  final processed = <dom.Element>{};

  for (final el in candidates) {
    if (isMathElement(el) || _hasProcessedAncestor(el, processed)) continue;
    final math = _extractMath(el);
    if (math == null) continue;
    if (el.parentNode == null) continue;
    el.replaceWith(buildMathElement(math.tex, display: math.display));
    processed.add(el);
  }
}

bool _hasProcessedAncestor(dom.Element el, Set<dom.Element> processed) {
  var p = el.parent;
  while (p != null) {
    if (processed.contains(p)) return true;
    p = p.parent;
  }
  return false;
}

({String tex, bool display})? _extractMath(dom.Element el) {
  String? tex;

  if (el.localName == 'script') {
    final type = (el.attributes['type'] ?? '').toLowerCase();
    if (type.startsWith('math/tex')) tex = el.text;
  }

  tex ??= el.attributes['data-tex'];
  tex ??= el.attributes['data-latex'];

  if ((tex == null || tex.trim().isEmpty) && el.localName == 'img') {
    final src = el.attributes['src'];
    if (src != null && src.isNotEmpty) {
      final uri = Uri.tryParse(src);
      final q = uri?.queryParameters['tex'] ?? uri?.queryParameters['latex'];
      if (q != null && q.trim().isNotEmpty) tex = q;
    }
    if ((tex == null || tex.trim().isEmpty) && el.classes.contains('latex')) {
      final alt = el.attributes['alt']?.trim();
      if (alt != null && alt.isNotEmpty) tex = alt;
    }
  }

  if (tex == null || tex.trim().isEmpty) {
    for (final a in el.querySelectorAll('annotation')) {
      final enc = (a.attributes['encoding'] ?? '').toLowerCase();
      if (enc.contains('tex')) {
        final t = a.text.trim();
        if (t.isNotEmpty) {
          tex = t;
          break;
        }
      }
    }
  }

  if (tex == null || tex.trim().isEmpty) {
    final math = el.localName == 'math' ? el : el.querySelector('math');
    tex = math?.attributes['alttext'];
  }

  if (tex == null || tex.trim().isEmpty) {
    if (el.localName != 'script') {
      for (final s in el.querySelectorAll('script')) {
        final type = (s.attributes['type'] ?? '').toLowerCase();
        if (type.startsWith('math/tex')) {
          final t = s.text.trim();
          if (t.isNotEmpty) {
            tex = t;
            break;
          }
        }
      }
    }
  }

  if (tex == null) return null;
  var cleaned = tex.trim();
  var display = _isDisplayMath(el);
  if (cleaned.startsWith(r'$$') && cleaned.endsWith(r'$$') && cleaned.length > 4) {
    cleaned = cleaned.substring(2, cleaned.length - 2).trim();
    display = true;
  } else if (cleaned.startsWith(r'$') && cleaned.endsWith(r'$') && cleaned.length > 2) {
    cleaned = cleaned.substring(1, cleaned.length - 1).trim();
  }
  if (cleaned.isEmpty) return null;
  return (tex: cleaned, display: display);
}

bool _isDisplayMath(dom.Element el) {
  if (el.localName == 'script') {
    return (el.attributes['type'] ?? '').toLowerCase().contains('mode=display');
  }
  final displayAttr = el.attributes['display']?.toLowerCase();
  if (displayAttr == 'true' || displayAttr == 'block') return true;
  if (el.attributes['data-display'] == 'true') return true;
  for (final c in el.classes) {
    final lc = c.toLowerCase();
    if (lc.contains('display') || lc.contains('mathml-display')) return true;
  }
  for (final s in el.querySelectorAll('script')) {
    final type = (s.attributes['type'] ?? '').toLowerCase();
    if (type.contains('math/tex') && type.contains('mode=display')) return true;
  }
  final parent = el.parent;
  if (parent != null) {
    for (final c in parent.classes) {
      final lc = c.toLowerCase();
      if (lc.contains('katex-display') || lc.contains('mathml-display')) return true;
    }
  }
  return false;
}

void _normalizeMathText(dom.Node node) {
  if (node is dom.Text) {
    final raw = node.data;
    if (!raw.contains(r'$') &&
        !raw.contains(r'\(') &&
        !raw.contains(r'\[')) {
      return;
    }
    final segments = splitMathText(raw);
    if (segments.length == 1 && segments.first.text != null) return;

    final parent = node.parentNode;
    if (parent == null) return;
    final idx = parent.nodes.indexOf(node);
    if (idx < 0) return;

    final replacement = <dom.Node>[];
    for (final seg in segments) {
      final text = seg.text;
      if (text != null) {
        if (text.isNotEmpty) replacement.add(dom.Text(text));
      } else if (seg.tex != null && seg.tex!.trim().isNotEmpty) {
        replacement.add(buildMathElement(seg.tex!, display: seg.display));
      }
    }
    parent.nodes.removeAt(idx);
    parent.nodes.insertAll(idx, replacement);
    return;
  }

  if (node is dom.Element) {
    final tag = node.localName ?? '';
    if (isMathElement(node) || _skipMathTextTags.contains(tag)) return;
  }

  for (final child in node.nodes.toList()) {
    _normalizeMathText(child);
  }
}

/// 扫描文本里的数学定界符。支持 `$$...$$`、`$...$`、`\[...\]`、`\(...\)`。
///
/// 单 `$` 的规则尽量贴近 Markdown/KaTeX：
/// - 开头 `$` 后面不能紧跟空白，结尾 `$` 前面不能是空白、后面不能紧跟数字
/// - 不跨单个文本节点里的换行（避免把整篇普通文本从 `$` 到 `$` 误配成公式）
/// - `\$` 视为转义，不当定界符
List<MathSegment> splitMathText(String input) {
  final out = <MathSegment>[];
  final len = input.length;
  var last = 0;
  var i = 0;

  void addText(String s) {
    if (s.isNotEmpty) out.add(MathSegment.text(s));
  }

  while (i < len) {
    final ch = input[i];

    if (ch == '\\' && i + 1 < len) {
      final next = input[i + 1];
      if (next == '(' || next == '[') {
        final close = next == '(' ? r'\)' : r'\]';
        final end = _findUnescaped(input, close, i + 2);
        if (end >= 0) {
          final content = input.substring(i + 2, end).trim();
          if (content.isNotEmpty) {
            addText(input.substring(last, i));
            out.add(MathSegment.math(content, display: next == '['));
            i = end + 2;
            last = i;
            continue;
          }
        }
      }
      i += 2;
      continue;
    }

    if (ch == r'$') {
      if (i + 1 < len && input[i + 1] == r'$') {
        final end = _findUnescaped(input, r'$$', i + 2);
        if (end >= 0) {
          final content = input.substring(i + 2, end).trim();
          if (content.isNotEmpty) {
            addText(input.substring(last, i));
            out.add(MathSegment.math(content, display: true));
            i = end + 2;
            last = i;
            continue;
          }
        }
        i += 2;
        continue;
      }

      if (i + 1 >= len || _isWhitespace(input.codeUnitAt(i + 1))) {
        i++;
        continue;
      }
      final end = _findInlineDollarClose(input, i + 1);
      if (end >= 0) {
        final content = input.substring(i + 1, end);
        if (content.isNotEmpty &&
            !content.contains('\n') &&
            !content.contains('\r') &&
            content.trim().isNotEmpty) {
          addText(input.substring(last, i));
          out.add(MathSegment.math(content.trim(), display: false));
          i = end + 1;
          last = i;
          continue;
        }
      }
      i++;
      continue;
    }

    i++;
  }

  addText(input.substring(last));
  return out.isEmpty ? [MathSegment.text(input)] : out;
}

int _findUnescaped(String s, String delim, int start) {
  for (var i = start; i <= s.length - delim.length; i++) {
    if (s.startsWith(delim, i) && !_isEscaped(s, i)) return i;
  }
  return -1;
}

int _findInlineDollarClose(String s, int start) {
  for (var i = start; i < s.length; i++) {
    if (s.codeUnitAt(i) != 0x24 || _isEscaped(s, i)) continue;
    if (i == start) return -1;
    if (_isWhitespace(s.codeUnitAt(i - 1))) continue;
    if (i + 1 < s.length && _isDigit(s.codeUnitAt(i + 1))) continue;
    return i;
  }
  return -1;
}

bool _isEscaped(String s, int index) {
  var n = 0;
  for (var j = index - 1; j >= 0 && s.codeUnitAt(j) == 0x5c; j--) {
    n++;
  }
  return n.isOdd;
}

bool _isWhitespace(int c) =>
    c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d || c == 0x0c || c == 0xa0;

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

/// 翻译前把公式换成占位符，翻译后再原样换回来——翻译引擎不用碰 TeX。
class ProtectedMath {
  const ProtectedMath(this.text, this.tokens);

  final String text;
  final List<String> tokens;

  bool get hasMath => tokens.isNotEmpty;
}

/// 把文本里的 `$...$` / `$$...$$` / `\(...\)` / `\[...\]` 换成 `[[M0]]` 占位符。
ProtectedMath protectMath(String input) {
  final segments = splitMathText(input);
  final tokens = <String>[];
  final buf = StringBuffer();
  for (final seg in segments) {
    if (seg.tex != null) {
      final idx = tokens.length;
      tokens.add(mathTokenText(seg.tex!, display: seg.display));
      buf.write('[[M$idx]]');
    } else if (seg.text != null) {
      buf.write(seg.text!);
    }
  }
  if (tokens.isEmpty) return ProtectedMath(input, const []);
  return ProtectedMath(buf.toString(), tokens);
}

/// 把译文里的 `[[M0]]` 换回公式。翻译引擎把占位符弄丢了的话，至少把公式补在末尾。
String restoreMath(String translated, List<String> tokens) {
  if (tokens.isEmpty) return translated;
  final used = List<bool>.filled(tokens.length, false);
  final out = StringBuffer();
  var last = 0;
  for (final m in RegExp(r'\[\[\s*M(\d+)\s*\]\]').allMatches(translated)) {
    final idx = int.tryParse(m.group(1)!);
    if (idx == null || idx < 0 || idx >= tokens.length) continue;
    out.write(translated.substring(last, m.start));
    out.write(tokens[idx]);
    used[idx] = true;
    last = m.end;
  }
  out.write(translated.substring(last));
  var result = out.toString();
  for (var i = 0; i < tokens.length; i++) {
    if (!used[i]) result = '$result ${tokens[i]}';
  }
  return result;
}
