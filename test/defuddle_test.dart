import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/markdown.dart';
import 'package:modu/data/models.dart';
import 'package:modu/data/readability.dart';

void main() {
  group('Defuddle 风格正文提取', () {
    test('优先选正文容器，并把隐藏元素、分享、相关文章清干净', () {
      const page = '''
<html><head><title>站点标题 - 示例</title>
<meta property="og:title" content="真正的标题"/>
</head><body>
<nav><a href="/">首页</a><a href="/hot">热门</a></nav>
<div class="markdown-body">
  <h1>真正的标题</h1>
  <div style="display:none">隐藏的推广文字</div>
  <div class="hidden">Tailwind 隐藏层</div>
  <span aria-hidden="true">读屏隐藏内容</span>
  <p>第一段正文，长度足够，包含逗号，也包含其它标点符号，用来验证正文被完整提取。</p>
  <div class="share-buttons"><a href="#">分享到微博</a><a href="#">分享到微信</a></div>
  <p>第二段正文，继续补充细节，包含逗号，长度也够，用来让打分算法认出主要内容。</p>
  <div class="related-posts"><h3>相关文章</h3><ul><li><a href="/a">另一篇文章</a></li></ul></div>
</div>
<aside class="sidebar"><p>侧栏推荐，点这里，点这里。</p></aside>
</body></html>''';
      final a = extractReadable(page, url: 'https://example.com/p/1');
      final text = a.blocks.map((b) => b.text).join('\n');
      expect(a.title, '真正的标题');
      expect(text, contains('第一段正文'));
      expect(text, contains('第二段正文'));
      expect(text, isNot(contains('隐藏的推广')));
      expect(text, isNot(contains('Tailwind 隐藏层')));
      expect(text, isNot(contains('读屏隐藏内容')));
      expect(text, isNot(contains('分享到微博')));
      expect(text, isNot(contains('另一篇文章')));
      expect(text, isNot(contains('侧栏推荐')));
      expect(text, isNot(contains('真正的标题')), reason: '与标题重复的首个 H1 应删掉');
    });

    test('没有 <p> 的正文容器也能按选择器优先选中', () {
      const page = '''
<html><body>
<main>
  <div class="article-content">
    <div>这是一段没有 p 标签包裹的正文内容，包含逗号，长度也足够让选择器打分认出它。</div>
    <div>第二段同样直接放在 div 里，包含逗号，用来验证 div 正文不会被丢掉。</div>
  </div>
</main>
<footer><p>版权所有 © 2025 示例站点，保留所有权利。</p></footer>
</body></html>''';
      final a = extractReadable(page, url: 'https://example.com/p/2');
      final text = a.blocks.map((b) => b.text).join('\n');
      expect(text, contains('没有 p 标签包裹的正文'));
      expect(text, contains('第二段同样直接放在 div 里'));
      expect(text, isNot(contains('版权所有')));
    });

    test('JSON-LD 里的标题、作者、摘要作为元数据兜底', () {
      const page = '''
<html><head>
<script type="application/ld+json">
{"@context":"https://schema.org","@type":"NewsArticle",
 "headline":"JSON-LD 标题","author":{"@type":"Person","name":"李四"},
 "description":"一段摘要","datePublished":"2025-06-01"}
</script></head><body><article>
<p>这里是正文段落，长度足够，包含逗号，也包含别的标点符号，用来凑够正文长度。</p>
<p>第二段正文，继续讲一些细节，包含逗号，也包含别的标点符号，保证提取完整。</p>
</article></body></html>''';
      final a = extractReadable(page, url: 'https://example.com/p/3');
      expect(a.title, 'JSON-LD 标题');
      expect(a.byline, '李四');
      expect(a.description, '一段摘要');
      expect(a.published, '2025-06-01');
    });

    test('标准化：标题锚点、H1→H2、懒加载图/picture/noscript', () {
      const page = '''
<html><body><article class="post-content">
  <h1>文章标题<a href="#top" class="heading-anchor">#</a></h1>
  <h2>小节标题<a href="#sec" class="anchor-link">¶</a></h2>
  <h1>另一个一级标题</h1>
  <p>正文段落，长度足够，包含逗号，也包含其它标点符号，用来保证提取结果正常。</p>
  <p><img data-src="/img/lazy.png" src="data:image/gif;base64,R0lGOD"/></p>
  <picture>
    <source srcset="/img/small.webp 400w, /img/large.webp 1200w"/>
    <img src="/img/fallback.jpg" alt="示例图"/>
  </picture>
  <noscript><img src="/img/noscript.jpg" alt="noscript 图"></noscript>
</article></body></html>''';
      final a = extractReadable(page, url: 'https://cdn.example.com/posts/1');
      final text = a.blocks.map((b) => b.text).join('\n');
      expect(text, contains('小节标题'));
      expect(text, isNot(contains('#')));
      expect(text, isNot(contains('¶')));
      expect(text, contains('另一个一级标题'));

      final headings = a.blocks.where((b) => b.kind == BlockKind.heading).toList();
      expect(headings.map((b) => b.text), contains('小节标题'));
      expect(headings.every((b) => b.html.startsWith('<h2')), isTrue,
          reason: 'H1 应转成 H2');

      final html = a.blocks.map((b) => b.html).join('\n');
      expect(html, contains('https://cdn.example.com/img/lazy.png'));
      expect(html, contains('https://cdn.example.com/img/large.webp'));
      expect(html, contains('https://cdn.example.com/img/noscript.jpg'));
    });

    test('标准化：代码块去按钮/语言保留，布局表格展开成段落', () {
      const page = '''
<html><body><article>
  <p>正文第一段，长度足够，包含逗号，也包含其它标点符号，保证文章被识别出来。</p>
  <div class="highlight">
    <pre class="language-dart"><button>Copy</button><code class="language-dart">void main() {
  print('hi');
}</code></pre>
  </div>
  <table><tr><td>
    <p>表格布局里的正文段落，长度足够，包含逗号，也包含其它标点符号，不能被当成表格。</p>
  </td></tr></table>
  <p>最后一段正文，长度足够，包含逗号，也包含其它标点符号，保证提取完整。</p>
</article></body></html>''';
      final a = extractReadable(page, url: 'https://example.com/p/4');
      final code = a.blocks.firstWhere((b) => b.kind == BlockKind.code);
      expect(code.text, contains("print('hi');"));
      expect(code.text, isNot(contains('Copy')));
      expect(code.html, contains('language-dart'));
      expect(a.blocks.any((b) => b.kind == BlockKind.table), isFalse);
      final text = a.blocks.map((b) => b.text).join('\n');
      expect(text, contains('表格布局里的正文段落'));
    });

    test('包裹在 hidden 容器里的正文，重试时能找回来', () {
      const page = '''
<html><body>
<div class="post-content">
  <div style="display:none">
    <p>这一整段正文被错误地包在隐藏容器里，长度足够，包含逗号，也包含其它标点符号。</p>
    <p>第二段同样被隐藏在容器里，包含逗号，也包含其它标点符号，内容非常多。</p>
  </div>
</div>
</body></html>''';
      final a = extractReadable(page, url: 'https://example.com/p/5');
      final text = a.blocks.map((b) => b.text).join('\n');
      expect(text, contains('这一整段正文被错误地包在隐藏容器里'));
    });


    test('快照里残留的译文包装/译文副本不会混进原文', () {
      const page = '''
<html><body><article class="post-content">
<p>第一段原文，长度足够，包含逗号，也包含其它标点符号，用来保证提取结果正常。</p>
<p><span class="modu-src">第二段原文，长度足够，包含逗号，也包含其它标点符号。</span><span class="modu-tr">第二段译文，不应该出现在原文里。</span></p>
<table data-modu-id="3" data-modu-tbl-src="3"><thead><tr><th>Symbol</th><th>Note</th></tr></thead>
<tbody><tr><td><span class="modu-math" data-tex="N" data-display="false">\$N\$</span></td><td>Model size</td></tr></tbody></table>
<table class="modu-table-tr" data-modu-tbl-for="3"><tr><td>译文表格</td></tr></table>
<p><span class="modu-f-copy">译文公式副本</span></p>
</article></body></html>''';
      final a = extractReadable(page, url: 'https://example.com/p');
      final text = a.blocks.map((b) => b.text).join('\n');
      expect(text, contains('第一段原文'));
      expect(text, contains('第二段原文'));
      expect(text, isNot(contains('第二段译文')));
      expect(text, isNot(contains('译文公式副本')));
      expect(text, isNot(contains('译文表格')));
      final tables = a.blocks.where((b) => b.kind == BlockKind.table).toList();
      expect(tables, hasLength(1));
      expect(tables.first.html, contains('data-tex="N"'));
    });



    test('藏在 display:none 播放器容器里的视频也要保留', () {
      const page = '''
<html><body><article class="post-content">
<p>正文段落，长度足够，包含逗号，也包含其它标点符号，保证正文提取正常。</p>
<div id="video-player" style="display:none">
  <video controls poster="/poster.jpg"><source src="/media/ep.mp4" type="video/mp4"></video>
</div>
<p>结尾段落，长度足够，包含逗号，也包含其它标点符号，保证正文提取完整。</p>
</article></body></html>''';
      final a = extractReadable(page, url: 'https://example.com/ep/1');
      final videos = a.blocks.where((b) => b.kind == BlockKind.video).toList();
      expect(videos, hasLength(1));
      expect(videos.first.html, contains('https://example.com/media/ep.mp4'));
      expect(videos.first.html, contains('https://example.com/poster.jpg'));
    });

    test('独立的视频/音频/iframe 会保留成媒体块', () {
      const page = '''
<html><body><article class="post-content">
<p>第一段正文，长度足够，包含逗号，也包含其它标点符号，保证正文提取正常。</p>
<video src="/media/a.mp4" poster="/media/a.jpg" controls=""></video>
<p><iframe src="https://www.youtube.com/embed/abc"></iframe></p>
<figure><video src="/media/b.mp4"></video><figcaption>视频说明</figcaption></figure>
<p>最后一段正文，长度足够，包含逗号，也包含其它标点符号，保证正文提取完整。</p>
</article></body></html>''';
      final a = extractReadable(page, url: 'https://example.com/post');
      final videos = a.blocks.where((b) => b.kind == BlockKind.video).toList();
      expect(videos.length, greaterThanOrEqualTo(3));
      final joined = videos.map((b) => b.html).join('\n');
      expect(joined, contains('https://example.com/media/a.mp4'));
      expect(joined, contains('https://example.com/media/a.jpg'));
      expect(joined, contains('https://www.youtube.com/embed/abc'));
      expect(joined, contains('https://example.com/media/b.mp4'));
      expect(videos.every((b) => !b.translatable), isTrue);

      final md = blocksToMarkdown(a.blocks, baseUrl: 'https://example.com/post');
      expect(md, contains('<video'));
      expect(md, contains('youtube.com/embed/abc'));
    });

    test('异步提取放到后台 isolate 也能正常返回', () async {
      const page = '''
<html><body><article>
<p>异步提取的正文段落，长度足够，包含逗号，也包含其它标点符号，用来确认 isolate 返回结果。</p>
<p>第二段正文，长度足够，包含逗号，也包含其它标点符号，保证提取结果正常。</p>
</article></body></html>''';
      final a = await extractReadableAsync(page, url: 'https://example.com/async');
      expect(a.blocks, isNotEmpty);
      expect(a.blocks.map((b) => b.text).join('\n'), contains('异步提取的正文段落'));
    });
  });

  group('HTML → Markdown', () {
    test('标题、强调、链接、图片 srcset、引用、代码、表格、公式', () {
      const html = '''
<article>
<h1>标题</h1>
<p>这是 <strong>加粗</strong> 和 <em>斜体</em>，还有 <a href="/a(b)" title="例子">链接</a>。</p>
<p><img src="/small.png" srcset="/small.png 400w, /big.png 1200w" alt="大图"></p>
<figure>
  <img src="/fig.png" alt="图">
  <figcaption>图注</figcaption>
</figure>
<blockquote><p>引用第一行<br>引用第二行</p></blockquote>
<pre><code class="language-dart">void main() {
  print('hi');
}</code></pre>
<ul><li>一</li><li>二<ul><li>嵌套</li></ul></li></ul>
<ol><li>甲</li><li>乙</li></ol>
<table><thead><tr><th>列 A</th><th>列 B</th></tr></thead>
<tbody><tr><td>x|y</td><td>2</td></tr></tbody></table>
<p>行内 <span class="modu-math" data-tex="a^2" data-display="false">\$a^2\$</span> 公式</p>
<p><span class="modu-math" data-tex="E=mc^2" data-display="true">\$\$E=mc^2\$\$</span></p>
</article>''';
      final md = htmlToMarkdown(html, baseUrl: 'https://example.com/p');
      expect(md, contains('# 标题'));
      expect(md, contains('**加粗**'));
      expect(md, contains('*斜体*'));
      expect(md, contains(r'[链接](https://example.com/a\(b\) "例子")'));
      expect(md, contains('![大图](https://example.com/big.png)'));
      expect(md, contains('![图](https://example.com/fig.png)\n\n图注'));
      expect(md, contains('> 引用第一行'));
      expect(md, contains('> 引用第二行'));
      expect(md, contains('```dart\nvoid main()'));
      expect(md, contains('- 一'));
      expect(md, contains('- 二\n  - 嵌套'));
      expect(md, contains('1. 甲'));
      expect(md, contains('2. 乙'));
      expect(md, contains('| 列 A | 列 B |'));
      expect(md, contains(r'| x\|y | 2 |'));
      expect(md, contains(r'$a^2$'));
      expect(md, contains('\$\$\nE=mc^2\n\$\$'));
    });

    test('任务列表、details、提取结果转 Markdown', () {
      const html = '''
<details><summary>点开</summary><p>里面的内容</p></details>
<ul>
  <li><input type="checkbox" checked> 已完成</li>
  <li><input type="checkbox"> 未完成</li>
</ul>''';
      final md = htmlToMarkdown(html);
      expect(md, contains('<details>'));
      expect(md, contains('<summary>点开</summary>'));
      expect(md, contains('里面的内容'));
      expect(md, contains('- [x] 已完成'));
      expect(md, contains('- [ ] 未完成'));

      const page = '''
<html><body><article>
<h1>标题</h1>
<p>正文第一段，长度足够，包含逗号，也包含其它标点符号。</p>
<ul><li>列表一</li><li>列表二</li></ul>
<p><img src="https://cdn.example.com/a.png" alt="图"></p>
</article></body></html>''';
      final a = extractReadable(page, url: 'https://example.com/x');
      final out = blocksToMarkdown(a.blocks, baseUrl: 'https://example.com/x');
      expect(out, contains('正文第一段'));
      expect(out, contains('- 列表一\n- 列表二'));
      expect(out, contains('![图](https://cdn.example.com/a.png)'));
    });
  });
}
