import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/models.dart';
import 'package:modu/ui/web_page.dart';
import 'package:modu/ui/webview_js.dart';

void main() {
  group('内嵌浏览器字符串结果解析', () {
    test('Android 双层 JSON 编码的 HTML 能解开', () {
      final html = '<html><body><p>正文</p></body></html>';
      expect(parseWebString(jsonEncode(jsonEncode(html))), html);
    });

    test('直接返回字符串 / 原生 String 都能用', () {
      expect(parseWebString('<p>hi</p>'), '<p>hi</p>');
      expect(parseWebString(jsonEncode('<p>hi</p>')), '<p>hi</p>');
    });

    test('空值和 null 返回 null', () {
      expect(parseWebString(null), isNull);
      expect(parseWebString(''), isNull);
      expect(parseWebString('null'), isNull);
      expect(parseWebString(42), isNull);
    });
  });

  group('阅读模式正文拼装', () {
    test('标题与首个一级标题重复时只保留一次', () {
      final html = buildReaderArticleHtml(
        title: '文章标题',
        blocks: const [
          Block(kind: BlockKind.heading, html: '<h1>文章标题</h1>', text: '文章标题'),
          Block(kind: BlockKind.paragraph, html: '<p>第一段</p>', text: '第一段'),
        ],
      );
      expect('<h1'.allMatches(html).length, 1);
      expect(html.contains('文章标题'), isTrue);
      expect(html.contains('<p>第一段</p>'), isTrue);
    });

    test('标题不重复时保留原文标题和署名', () {
      final html = buildReaderArticleHtml(
        title: '标题 & <测试>',
        byline: '作者',
        blocks: const [
          Block(kind: BlockKind.paragraph, html: '<p>正文</p>', text: '正文'),
          Block(kind: BlockKind.image, html: '<img src="a.jpg"/>'),
          Block(kind: BlockKind.divider, html: '<hr/>'),
        ],
      );
      expect(html.contains('标题 &amp; &lt;测试&gt;'), isTrue);
      expect(html.contains('modu-reader-byline'), isTrue);
      expect(html.contains('translate="no"'), isTrue);
      expect(html.contains('<figure><img src="a.jpg"/></figure>'), isTrue);
      expect(html.contains('<hr/>'), isTrue);
    });


    test('阅读模式保留视频/iframe 块并带自适应样式', () {
      final html = buildReaderArticleHtml(
        title: '视频文章',
        blocks: const [
          Block(
            kind: BlockKind.video,
            html: '<video src="https://cdn.example.com/v.mp4" controls=""></video>',
          ),
          Block(
            kind: BlockKind.video,
            html: '<iframe src="https://www.youtube.com/embed/x"></iframe>',
          ),
        ],
      );
      expect(html, contains('<video src="https://cdn.example.com/v.mp4"'));
      expect(html, contains('<iframe src="https://www.youtube.com/embed/x"'));
      expect(kReaderCss, contains('#modu-reader video'));
      expect(kReaderCss, contains('#modu-reader iframe'));
    });

    test('去广告脚本包含关键选择器和幂等标记', () {
      final js = buildAdBlockJs();
      expect(js.contains('__moduAdBlock'), isTrue);
      expect(js.contains('adsbygoogle'), isTrue);
      expect(js.contains('MutationObserver'), isTrue);
    });
  });
    test('进出阅读模式会暂停原页面音视频并恢复 iframe', () {
      final on = buildReaderOnJs('<p>正文</p>');
      expect(on.contains('audio, video'), isTrue);
      expect(on.contains('.pause()'), isTrue);
      expect(on.contains('data-modu-src'), isTrue);
      final off = buildReaderOffJs();
      expect(off.contains('.pause()'), isTrue);
      expect(off.contains('iframe[data-modu-src]'), isTrue);
    });

    test('应用退后台/关闭时的暂停脚本会 pause 媒体并卸掉嵌入 iframe', () {
      final pause = buildPauseMediaJs();
      expect(pause.contains('audio, video'), isTrue);
      expect(pause.contains('.pause()'), isTrue);
      expect(pause.contains('data-modu-paused-src'), isTrue);
      final resume = buildResumePausedMediaJs();
      expect(resume.contains('iframe[data-modu-paused-src]'), isTrue);
    });

    test('阅读模式快照脚本会清理译文并还原 MathJax 公式源', () {
      final js = buildReaderSnapshotJs();
      expect(js.contains('.modu-tr'), isTrue);
      expect(js.contains('.modu-src'), isTrue);
      expect(js.contains('.modu-table-tr'), isTrue);
      expect(js.contains('startup.document'), isTrue);
      expect(js.contains('document.math'), isTrue);
      expect(js.contains('data-tex'), isTrue);
      expect(js.contains('math/tex'), isTrue);
    });

}
