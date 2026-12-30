import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/extractor.dart';
import 'package:modu/data/models.dart';
import 'package:modu/data/readability.dart';

void main() {
  group('RSS 解析', () {
    const rss = '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel>
    <title>少数派</title>
    <link>https://sspai.com</link>
    <description>desc</description>
    <item>
      <title>第一篇</title>
      <link>https://sspai.com/post/1</link>
      <guid isPermaLink="false">post-1</guid>
      <pubDate>Tue, 03 Jun 2025 05:38:00 GMT</pubDate>
      <description><![CDATA[<p>摘要文本</p>]]></description>
      <content:encoded><![CDATA[<p>完整正文，段落一。</p><p>段落二。</p>]]></content:encoded>
    </item>
    <item>
      <title>第二篇</title>
      <link>https://sspai.com/post/2</link>
      <pubDate>2025-06-04T08:00:00Z</pubDate>
      <description>纯文本摘要</description>
    </item>
    <item>
      <title>第二篇（重复 guid）</title>
      <link>https://sspai.com/post/2</link>
    </item>
  </channel>
</rss>''';

    test('RSS 2.0 字段与去重', () {
      final f = parseFeed(rss, 'https://sspai.com/feed');
      expect(f.title, '少数派');
      expect(f.siteUrl, 'https://sspai.com');
      expect(f.items.length, 2, reason: '同 link 的条目应视为重复');

      final a = f.items.first;
      expect(a.title, '第一篇');
      expect(a.url, 'https://sspai.com/post/1');
      expect(a.guid, 'post-1');
      expect(a.contentHtml, contains('完整正文'));
      expect(a.summaryHtml, contains('摘要文本'));
      expect(a.publishedAt, isNotNull);
      // RFC 822 时间要能正确解析（Dart 自带的 parse 不支持）
      expect(a.publishedAt!.toUtc().hour, 5);
      expect(a.publishedAt!.toUtc().day, 3);

      final b = f.items[1];
      expect(b.publishedAt!.toUtc(), DateTime.utc(2025, 6, 4, 8));
    });

    test('Atom 解析', () {
      const atom = '''
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>阮一峰的网络日志</title>
  <link href="https://www.ruanyifeng.com/blog/"/>
  <icon>https://www.ruanyifeng.com/favicon.ico</icon>
  <entry>
    <title>科技爱好者周刊</title>
    <link rel="alternate" href="https://www.ruanyifeng.com/blog/2025/06/weekly.html"/>
    <id>tag:blog,2025:weekly</id>
    <published>2025-06-06T08:00:00+08:00</published>
    <author><name>阮一峰</name></author>
    <content type="html">&lt;p&gt;正文内容&lt;/p&gt;</content>
  </entry>
</feed>''';
      final f = parseFeed(atom, 'https://www.ruanyifeng.com/blog/atom.xml');
      expect(f.title, '阮一峰的网络日志');
      expect(f.siteUrl, 'https://www.ruanyifeng.com/blog/');
      expect(f.iconUrl, 'https://www.ruanyifeng.com/favicon.ico');
      expect(f.items, hasLength(1));
      expect(f.items.first.author, '阮一峰');
      expect(f.items.first.publishedAt!.toUtc(), DateTime.utc(2025, 6, 6, 0));
    });

    test('非法内容抛异常', () {
      expect(() => parseFeed('<html><body>hi</body></html>', 'https://x.com'),
          throwsA(isA<FeedFormatException>()));
    });
  });

  group('feed 自带内容是否算全文', () {
    String repeat(String s, int n) => List.filled(n, s).join();

    test('短摘要不算全文', () {
      final summary = '<p>${repeat('这是一段摘要。', 5)}</p>';
      expect(feedContentIsFullArticle(summary, summary), isFalse);
    });

    test('长度够且明显长于摘要 → 算全文', () {
      final summary = '<p>${repeat('摘要句子。', 8)}</p>';
      final content = '<p>${repeat('正文句子内容更长一些。', 60)}</p>';
      expect(feedContentIsFullArticle(content, summary), isTrue);
    });

    test('长度够但和摘要一样长 → 只是摘要的放大版，不算', () {
      final same = '<p>${repeat('一模一样的内容。', 50)}</p>';
      expect(feedContentIsFullArticle(same, same), isFalse);
    });

    test('没有摘要时只看长度', () {
      final content = '<p>${repeat('正文内容。', 100)}</p>';
      expect(feedContentIsFullArticle(content, null), isTrue);
      expect(feedContentIsFullArticle(null, null), isFalse);
    });
  });

  group('抓取失败的原因分类', () {
    test('被反爬拦截不再劝用户重试', () {
      final e = ArticleFetcher.httpFailure(403);
      expect(e.failure, FetchFailure.blocked);
      expect(e.retryable, isFalse);
      expect(e.message, contains('403'));
      expect(e.message, contains('反爬'), reason: '要说人话，别只丢状态码');
    });

    test('404 / 410 是内容没了，也不重试', () {
      for (final code in [404, 410]) {
        final e = ArticleFetcher.httpFailure(code);
        expect(e.failure, FetchFailure.notFound);
        expect(e.retryable, isFalse);
      }
    });

    test('限流与服务端错误值得重试', () {
      expect(ArticleFetcher.httpFailure(429).retryable, isTrue);
      expect(ArticleFetcher.httpFailure(500).retryable, isTrue);
      expect(ArticleFetcher.httpFailure(503).failure, FetchFailure.server);
    });

    test('401 和 403 一样归为被拒绝', () {
      expect(ArticleFetcher.httpFailure(401).failure, FetchFailure.blocked);
    });
  });

  group('正文提取', () {
    const page = '''
<!DOCTYPE html>
<html><head><title>一篇文章 - 某站点</title>
<meta property="og:title" content="真正抓到的正文标题"/>
<meta name="author" content="张三"/>
</head>
<body>
<nav><a href="/">首页</a><a href="/about">关于</a></nav>
<div class="sidebar"><p>侧栏推荐阅读，点这里，点这里，点这里。</p></div>
<article class="post-content">
  <h1>真正抓到的正文标题</h1>
  <p>这是正文的第一段，长度足够让打分算法把它当成主要内容，包含逗号，也包含一些别的标点。</p>
  <p>第二段讲了一些更具体的东西，例如性能、内存占用和启动时间，顺便还有一个 <a href="/rel/link">相对链接</a>。</p>
  <blockquote>引用一句话。</blockquote>
  <pre><code>void main() {}</code></pre>
  <ul><li>列表项一</li><li>列表项二</li></ul>
  <figure><img data-src="/img/a.jpg" src="data:image/gif;base64,R0lGOD"/><figcaption>图注</figcaption></figure>
</article>
<footer><p>版权所有 © 2025，保留所有权利，联系方式见下。</p></footer>
</body></html>''';

    test('提取出正文、去掉导航与侧栏', () {
      final a = extractReadable(page, url: 'https://example.com/posts/1');
      final text = a.blocks.map((b) => b.text).join('\n');

      expect(a.title, '真正抓到的正文标题');
      expect(a.byline, '张三');
      expect(text, contains('这是正文的第一段'));
      expect(text, contains('第二段讲了一些更具体的东西'));
      expect(text, isNot(contains('侧栏推荐')));
      expect(text, isNot(contains('版权所有')));

      final kinds = a.blocks.map((b) => b.kind).toSet();
      expect(kinds, contains(BlockKind.quote));
      expect(kinds, contains(BlockKind.code));
      expect(kinds, contains(BlockKind.list));
      expect(kinds, contains(BlockKind.image));

      // 相对链接要转成绝对地址；懒加载图要用 data-src
      final html = a.blocks.map((b) => b.html).join();
      expect(html, contains('https://example.com/rel/link'));
      expect(html, contains('https://example.com/img/a.jpg'));
    });

    test('只有图片的段落不会把图弄丢', () {
      const html = '''
<article>
  <p>第一段有足够的文字长度，用来保证这段会被当成正文的一部分保留下来。</p>
  <p><img src="https://cdn.example.com/a.webp" alt="" /></p>
  <p><img src="https://cdn.example.com/b.png" alt="说明" /></p>
  <h2>一节标题</h2>
  <p>第二段也有足够的文字长度，包含逗号，也包含一些别的标点符号。</p>
</article>''';
      final a = extractReadable(html, url: 'https://example.com/post');
      final imgs = a.blocks.where((b) => b.kind == BlockKind.image).toList();
      expect(imgs, hasLength(2));
      expect(imgs.first.html, contains('https://cdn.example.com/a.webp'));
      expect(imgs.last.html, contains('b.png'));
    });

    test('图片懒加载属性会被换成 src', () {
      const html = '''
<article>
  <p>正文段落，长度足够让打分算法把它当成主要内容，包含逗号，也包含其它标点。</p>
  <p><img data-src="/img/lazy.jpg" src="data:image/gif;base64,R0lGOD" /></p>
</article>''';
      final a = extractReadable(html, url: 'https://example.com/post');
      final img = a.blocks.firstWhere((b) => b.kind == BlockKind.image);
      expect(img.html, contains('https://example.com/img/lazy.jpg'));
    });

    test('正文被 class 含 comment 的容器包着时，不能整块删掉', () {
      const page = '''
<html><body>
  <nav><a href="/">首页</a></nav>
  <article>
    <header><h1>关于破冰与同频</h1><div>阅读 2171 喜欢 7</div></header>
    <div class="group/comment-block relative lg:pr-14">
      <div class="rich-content mt-10">
        <p>这是文章的第一段正文，长度足够让它被当成主要内容，包含逗号，也包含其它标点。</p>
        <p>第二段继续展开，讲了更多细节，比如性能、内存占用，以及启动时间。</p>
        <p>第三段收尾，同样是足够长的中文段落，用来确保提取结果包含全部正文。</p>
      </div>
    </div>
  </article>
  <div class="sidebar"><p>侧栏推荐，点这里，点这里。</p></div>
</body></html>''';
      final a = extractReadable(page, url: 'https://example.com/post');
      final text = a.blocks.map((b) => b.text).join('\n');
      expect(text, contains('这是文章的第一段正文'));
      expect(text, contains('第三段收尾'));
      expect(text, isNot(contains('侧栏推荐')));
      expect(a.charCount, greaterThan(100));
    });

    test('真正的侧栏（class 命中且文本少）仍然被剔除', () {
      const page = '''
<html><body>
  <article>
    <p>正文段落一，长度足够，包含逗号，也包含句号。</p>
    <p>正文段落二，同样足够长，用来确保主体内容被识别出来。</p>
    <p>正文段落三，继续补充信息，使得字符总量明显多于侧栏。</p>
  </article>
  <aside class="sidebar related"><p>相关推荐：一点点文字。</p></aside>
</body></html>''';
      final a = extractReadable(page, url: 'https://example.com/post');
      final text = a.blocks.map((b) => b.text).join('\n');
      expect(text, contains('正文段落一'));
      expect(text, isNot(contains('相关推荐')));
    });

    test('多个同级小节（派早报那种）全部抓到，不只第一节', () {
      const html = '''
<html><body>
<article>
  <div class="article__main__wrapper">
    <div class="post__body__extend__item">
      <h2>第一节</h2>
      <div class="post__body__extend__item__content wangEditor-txt">
        <p>第一节的正文段落，长度足够，包含逗号，也包含一些别的标点符号，用来让算法打分。</p>
        <p>第一节的第二段，继续补充细节，长度也够，包含逗号，再说一点别的内容。</p>
      </div>
      <div class="comment__list"><p>评论区的内容不该混进来，点这里，点这里。</p></div>
    </div>
    <div class="post__body__extend__item">
      <h2>第二节</h2>
      <div class="post__body__extend__item__content wangEditor-txt">
        <p>第二节的正文段落，长度足够，包含逗号，也包含一些别的标点符号，用来让算法打分。</p>
        <p>第二节的第二段，继续补充细节，长度也够，包含逗号，再说一点别的内容。</p>
      </div>
      <div class="comment__list"><p>评论区的内容不该混进来，点这里，点这里。</p></div>
    </div>
    <div class="post__body__extend__item">
      <h2>第三节</h2>
      <div class="post__body__extend__item__content wangEditor-txt">
        <p>第三节的正文段落，长度足够，包含逗号，也包含一些别的标点符号，用来让算法打分。</p>
        <p>第三节的第二段，继续补充细节，长度也够，包含逗号，再说一点别的内容。</p>
      </div>
    </div>
  </div>
</article>
</body></html>''';
      final a = extractReadable(html, url: 'https://sspai.com/post/120876');
      final text = a.blocks.map((b) => b.text).join('\n');
      expect(text, contains('第一节的正文段落'));
      expect(text, contains('第二节的正文段落'));
      expect(text, contains('第三节的正文段落'));
      expect(text, isNot(contains('评论区的内容')));
    });

    test('代码块不参与翻译', () {
      final a = extractReadable(page, url: 'https://example.com/posts/1');
      final code = a.blocks.firstWhere((b) => b.kind == BlockKind.code);
      expect(code.translatable, isFalse);
      final p = a.blocks.firstWhere((b) => b.kind == BlockKind.paragraph);
      expect(p.translatable, isTrue);
    });
  });
}
