import 'package:material_ui/material_ui.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/math_markup.dart';
import 'package:modu/data/models.dart';
import 'package:modu/data/readability.dart';
import 'package:modu/services/translation.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_view.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('LaTeX 定界符解析', () {
    test('常见定界符都能识别，货币与转义不算公式', () {
      final segs = splitMathText(
        r'质量 $E=mc^2$，价格 $5 和 $10，转义 \$x\$，块 \[a+b\] 与 \(c\)',
      );
      final maths = segs.where((s) => s.tex != null).toList();
      expect(maths.map((s) => s.tex), ['E=mc^2', 'a+b', 'c']);
      expect(maths.map((s) => s.display), [false, true, false]);
      expect(segs.map((s) => s.text ?? '').join(), contains(r'\$x\$'));
      expect(segs.map((s) => s.text ?? '').join(), contains(r'$5 和 $10'));
    });

    test(r'独立的 $$...$$ 识别为行间公式', () {
      final segs = splitMathText(r'前 $$\\frac{a}{b}$$ 后');
      final maths = segs.where((s) => s.tex != null).toList();
      expect(maths, hasLength(1));
      expect(maths.first.tex, r'\\frac{a}{b}');
      expect(maths.first.display, isTrue);
    });
  });

  group('正文提取保留公式', () {
    test('知乎 .ztext-math[data-tex]：行内 + 行间', () {
      const html = '''
<html><body><article>
  <p>质能方程 <span class="ztext-math" data-tex="E=mc^2"><script type="math/tex">E=mc^2</script></span> 很重要，这段正文长度足够被识别为文章主体内容。</p>
  <p><span class="ztext-math" data-tex="\\frac{a}{b}"><script type="math/tex; mode=display">\\frac{a}{b}</script></span></p>
</article></body></html>''';
      final a = extractReadable(html, url: 'https://zhuanlan.zhihu.com/p/1');
      final out = a.blocks.map((b) => b.html).join();
      final text = a.blocks.map((b) => b.text).join('\n');

      expect(out, isNot(contains('ztext-math')));
      expect(out, contains('class="modu-math"'));
      expect(out, contains('data-tex="E=mc^2"'));
      expect(out, contains('data-display="false"'));
      expect(out, contains('data-tex="\\frac{a}{b}"'));
      expect(out, contains('data-display="true"'));
      expect(text, contains(r'$E=mc^2$'));
      expect(text, contains(r'$$\frac{a}{b}$$'));
    });

    test('MathJax / KaTeX 的 annotation 提取，SVG 不残留', () {
      const html = '''
<html><body><article>
  <p>MathJax 公式 <mjx-container display="true"><svg><path d="M0 0"/></svg><math><semantics><annotation encoding="application/x-tex">x^2+y^2</annotation></semantics></math></mjx-container> 结束，这段文字足够长以便提取正文。</p>
  <p>KaTeX 公式 <span class="katex-display"><span class="katex"><span class="katex-mathml"><math><semantics><annotation encoding="application/x-tex">\\sum_{i=1}^n i</annotation></semantics></math></span></span></span> 结束，这段文字也足够长。</p>
</article></body></html>''';
      final a = extractReadable(html, url: 'https://example.com/p');
      final out = a.blocks.map((b) => b.html).join();
      final text = a.blocks.map((b) => b.text).join('\n');

      expect(out, contains('data-tex="x^2+y^2"'));
      expect(out, contains('data-display="true"'));
      expect(out, contains('data-tex="\\sum_{i=1}^n i"'));
      expect(out, isNot(contains('<svg')));
      expect(out, isNot(contains('mjx-container')));
      expect(text, contains(r'$$x^2+y^2$$'));
    });

    test('数学公式里的 alttext 与独立 math/tex script', () {
      const html = r'''
<html><body><article>
  <p>维基公式 <math alttext="\sqrt{x}"><mrow><msqrt><mi>x</mi></msqrt></mrow></math> 内容，这段文字足够长以便被提取成正文。</p>
  <p>独立脚本 <script type="math/tex; mode=display">z=1</script> 内容，这段文字也足够长。</p>
</article></body></html>''';
      final a = extractReadable(html, url: 'https://example.com/p');
      final out = a.blocks.map((b) => b.html).join();
      final text = a.blocks.map((b) => b.text).join('\n');

      expect(out, contains('data-tex="\\sqrt{x}"'));
      expect(out, contains('data-tex="z=1"'));
      expect(out, contains('data-display="true"'));
      expect(text, contains(r'$\sqrt{x}$'));
    });

    test(r'文本里的 $...$ / $$...$$ / \(...\) / \[...\] 转成标记，code 内不转', () {
      const html = r'''
<html><body><article>
  <p>行内 $a^2+b^2=c^2$ 公式，块 \[ \int_0^1 x dx \] 和 \(y=1\)，这段正文足够长以便保留。</p>
  <p>代码 <code>$not_math$</code> 里的内容不解析，段落文字足够长以免被清理掉。</p>
  <p>$$ \begin{matrix} a & b \\ c & d \end{matrix} $$</p>
</article></body></html>''';
      final a = extractReadable(html, url: 'https://example.com/p');
      final out = a.blocks.map((b) => b.html).join();

      expect(out, contains('data-tex="a^2+b^2=c^2"'));
      expect(out, contains('data-tex="\\int_0^1 x dx"'));
      expect(out, contains('data-tex="y=1"'));
      expect(out, contains('data-tex="\\begin{matrix} a &amp; b \\\\ c &amp; d \\end{matrix}"'));
      expect(out, contains(r'<code>$not_math$</code>'));
    });

    test('知乎 equation 图片地址里的 tex 也能还原成公式', () {
      const html = '''
<html><body><article>
  <p>图片公式 <img src="https://www.zhihu.com/equation?tex=E%3Dmc%5E2" alt=""> 内容，这段正文足够长以便被提取成文章主体。</p>
</article></body></html>''';
      final a = extractReadable(html, url: 'https://zhuanlan.zhihu.com/p/1');
      final out = a.blocks.map((b) => b.html).join();
      expect(out, contains('data-tex="E=mc^2"'));
      expect(out, isNot(contains('<img')));
    });

    test('整段只有公式也不会被当成空段落丢掉', () {
      const html = r'''
<html><body><article>
  <p>前面的说明文字足够长，用来让正文容器被算法选中，包含逗号与标点。</p>
  <p>$x=1$</p>
  <p>后面的说明文字同样足够长，用来保证正文总字数达到提取要求。</p>
</article></body></html>''';
      final a = extractReadable(html, url: 'https://example.com/p');
      final text = a.blocks.map((b) => b.text).join('\n');
      expect(text, contains(r'$x=1$'));
      expect(a.blocks.any((b) => b.html.contains('data-tex="x=1"')), isTrue);
    });
  });

  group('翻译时公式只做占位、不送翻译，结果里要回来', () {
    test('protectMath / restoreMath 往返，占位符丢了也把公式补回去', () {
      final p = protectMath(r'能量 $E=mc^2$ 和 $$\frac{a}{b}$$ 都在。');
      // 公式内容不直接送给翻译引擎
      expect(p.text, isNot(contains('E=mc^2')));
      expect(p.text, isNot(contains(r'\frac')));
      expect(p.tokens, [r'$E=mc^2$', r'$$\frac{a}{b}$$']);

      final ok = restoreMath('能量 [[M0]] 和 [[M1]] 都在。', p.tokens);
      expect(ok, contains(r'$E=mc^2$'));
      expect(ok, contains(r'$$\frac{a}{b}$$'));

      final lost = restoreMath('能量 都在。', p.tokens);
      expect(lost, contains(r'$E=mc^2$'));
      expect(lost, contains(r'$$\frac{a}{b}$$'));
    });

    test('translateBlocks 发给引擎的是占位符，落库/展示的译文带公式', () async {
      final seen = <String>[];
      final engine = _EchoEngine(seen);
      final service = TranslationService(engine: engine);
      final out = await service.translateBlocks(
        articleId: 1,
        blocks: const [
          Block(
            kind: BlockKind.paragraph,
            html: '<p>能量 <span class="modu-math" data-tex="E=mc^2">\$E=mc^2\$</span> 很重要。</p>',
            text: r'能量 $E=mc^2$ 很重要。',
          ),
        ],
        target: 'zh-CN',
        loadCache: () async => <int, String>{},
        saveCache: (i, h, t) async {},
        force: true,
      );
      expect(seen, isNotEmpty);
      expect(seen.join(), isNot(contains('E=mc^2')));
      expect(seen.join(), contains('[[M0]]'));
      expect(out[0], contains(r'$E=mc^2$'));
    });

    test('translateSegments 同样保住网页段落里的公式', () async {
      final seen = <String>[];
      final service = TranslationService(engine: _EchoEngine(seen));
      final out = await service.translateSegments(
        [r'The equation $E=mc^2$ is important.'],
        target: 'zh-CN',
      );
      expect(seen.join(), isNot(contains('E=mc^2')));
      expect(out[0], isNotNull);
      expect(out[0], contains(r'$E=mc^2$'));
    });
  });

  testWidgets('表格单元格里的行间公式不会和 IntrinsicHeight 冲突', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoTranslate', '0');
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(
        guid: 'a',
        title: 'Table Math',
        url: 'https://x.com/a',
        contentHtml: '<p>${'body text. ' * 30}</p>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;
    db.saveBlocks(id, const [
      Block(
        kind: BlockKind.table,
        html: '<table><tr><th>x</th><td>'
            '<span class="modu-math" data-tex="\\frac{a}{b}" data-display="true">'
            r'$$\frac{a}{b}$$</span></td><td>'
            '<span class="modu-math" data-tex="E=mc^2" data-display="false">'
            r'$E=mc^2$</span></td></tr></table>',
      ),
    ], ContentSource.web);
    db.setContentSource(id, ContentSource.web);

    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    addTearDown(db.close);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: const MaterialApp(
        home: Scaffold(
          body: ReaderView(articleId: 1, showHeader: false, onBack: _noop),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(Math), findsWidgets);
  });

  testWidgets('阅读页用 Math 渲染行内/行间公式，译文里的公式也能渲染', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoTranslate', '0');
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(
        guid: 'a',
        title: 'Math Article',
        url: 'https://x.com/a',
        contentHtml: '<p>${'body text. ' * 30}</p>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;

    db.saveBlocks(id, const [
      Block(
        kind: BlockKind.paragraph,
        html: '<p>质能方程 <span class="modu-math" data-tex="E=mc^2" data-display="false">\$E=mc^2\$</span> 很重要。</p>',
        text: r'质能方程 $E=mc^2$ 很重要。',
      ),
      Block(
        kind: BlockKind.paragraph,
        html: '<p><span class="modu-math" data-tex="\\frac{a}{b}" data-display="true">\$\$\\frac{a}{b}\$\$</span></p>',
        text: r'$$\frac{a}{b}$$',
      ),
    ], ContentSource.web);
    db.setContentSource(id, ContentSource.web);
    db.setViewMode(id, 'translated');
    db.saveTranslation(
      id,
      0,
      'zh-CN',
      'h',
      r'译文保留 $E=mc^2$ 公式。',
      source: ContentSource.web,
    );

    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    addTearDown(db.close);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: const MaterialApp(
        home: Scaffold(
          body: ReaderView(articleId: 1, showHeader: false, onBack: _noop),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(Math), findsWidgets);
  });
  test('阅读模式快照里的 MathJax 输出（带 data-tex）和表格公式都能保住', () {
    const html = '''
<html><body><article class="post-content">
<p>正文段落，长度足够，包含逗号和其它标点符号，也包含一个行内公式
<mjx-container class="MathJax" jax="CHTML" data-tex="L" data-display="false"><mjx-math><mi>L</mi></mjx-math></mjx-container>。</p>
<table>
<thead><tr><th>Symbol</th><th>Note</th></tr></thead>
<tbody>
<tr><td><mjx-container class="MathJax" jax="CHTML" data-tex="N" data-display="false"><mjx-math><mi>N</mi></mjx-math></mjx-container></td><td>Model size</td></tr>
<tr><td><mjx-container class="MathJax" jax="CHTML" data-tex="C \\approx 6ND" data-display="false"><mjx-math></mjx-math></mjx-container></td><td>Compute</td></tr>
</tbody></table>
<p>最后一段正文，长度足够，包含逗号和其它标点符号，保证正文提取完整。</p>
</article></body></html>''';
    final a = extractReadable(html, url: 'https://example.com/post');
    final tables = a.blocks.where((b) => b.kind == BlockKind.table).toList();
    expect(tables, hasLength(1));
    expect(tables.first.html, contains('data-tex="N"'));
    expect(tables.first.html, contains('data-tex="C \\approx 6ND"'));
    expect(tables.first.html, contains(r'$C \approx 6ND$'));
    final text = a.blocks.map((b) => b.text).join('\n');
    expect(text, isNot(contains('mjx-math')));
    expect(text, contains(r'$L$'));
  });

}

class _EchoEngine implements TranslationEngine {
  _EchoEngine(this.seen);
  final List<String> seen;

  @override
  String get id => 'echo';
  @override
  String get name => '回显';

  @override
  Future<String> translate(String text, {required String target, String? source}) async {
    seen.add(text);
    return text;
  }

}

void _noop() {}
