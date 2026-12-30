import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/models.dart';
import 'package:modu/data/readability.dart';
import 'package:modu/data/site_extractors.dart';

void main() {
  group('米游社站点提取', () {
    test('识别文章链接里的 post_id', () {
      expect(
        miyoushePostId(Uri.parse('https://www.miyoushe.com/bh3/article/80437690')),
        '80437690',
      );
      expect(
        miyoushePostId(Uri.parse('https://www.miyoushe.com/ys/article/123?x=1')),
        '123',
      );
      expect(miyoushePostId(Uri.parse('https://example.com/bh3/article/1')), isNull);
      expect(miyoushePostId(Uri.parse('https://www.miyoushe.com/bh3/home')), isNull);
    });

    test('getPostFull 的 content JSON（describe + imgs）转正文', () {
      final body = jsonEncode({
        'retcode': 0,
        'data': {
          'post': {
            'post': {
              'subject': '格蕾修生日贺图',
              'content': jsonEncode({
                'describe': '一直在画动画，好久没画插画了。\n这次画了贺图。',
                'imgs': ['https://upload-bbs.miyoushe.com/a.png'],
              }),
              'cover': 'https://upload-bbs.miyoushe.com/a.png',
            },
            'user': {'nickname': '绘世者Lin'},
          },
        },
      });
      final html = buildMiyousheArticleHtml(body);
      expect(html, isNotNull);
      expect(html, contains('格蕾修生日贺图'));
      expect(html, contains('一直在画动画'));
      expect(html, contains('这次画了贺图'));
      expect(html, contains('https://upload-bbs.miyoushe.com/a.png'));
      expect(html, contains('绘世者Lin'));

      final a = extractReadable(html!, url: 'https://www.miyoushe.com/bh3/article/80437690');
      expect(a.title, '格蕾修生日贺图');
      expect(a.byline, '绘世者Lin');
      expect(a.blocks.map((b) => b.text).join('\n'), contains('一直在画动画'));
      expect(a.blocks.any((b) => b.kind == BlockKind.image), isTrue);
    });

    test('structured_content（Quill Delta）里的文字和图片都能还原', () {
      final body = jsonEncode({
        'retcode': 0,
        'data': {
          'post': {
            'post': {
              'subject': '测试文章',
              'content': '{}',
              'structured_content': jsonEncode([
                {'insert': '第一段文字，包含逗号，也包含其它标点符号。\n'},
                {'insert': {'image': 'https://upload-bbs.miyoushe.com/b.png'}},
                {'insert': '第二段文字，包含逗号，也包含其它标点符号。\n'},
              ]),
            },
            'user': {'nickname': '作者'},
          },
        },
      });
      final html = buildMiyousheArticleHtml(body);
      expect(html, isNotNull);
      expect(html, contains('第一段文字'));
      expect(html, contains('第二段文字'));
      expect(html, contains('https://upload-bbs.miyoushe.com/b.png'));
    });

    test('只有 image_list 时也不至于全空', () {
      final body = jsonEncode({
        'retcode': 0,
        'data': {
          'post': {
            'post': {
              'subject': '只有图',
              'content': '',
              'images': ['https://upload-bbs.miyoushe.com/c.png'],
            },
          },
        },
      });
      final html = buildMiyousheArticleHtml(body);
      expect(html, isNotNull);
      expect(html, contains('https://upload-bbs.miyoushe.com/c.png'));
    });

    test('错误响应不会崩', () {
      expect(buildMiyousheArticleHtml('not json'), isNull);
      expect(buildMiyousheArticleHtml(jsonEncode({'retcode': 1})), isNull);
      expect(buildMiyousheArticleHtml(jsonEncode({'data': {'post': {'post': {}}}})), isNull);
    });
  });
}
