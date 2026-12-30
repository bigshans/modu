import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/article_image.dart';
import 'package:modu/ui/article_video.dart';
import 'package:modu/ui/reader_view.dart';
import 'package:sqlite3/sqlite3.dart';

/// 译文是纯文本，段落里夹的图不会跟着翻过来。
/// 以前只显示译文时这些图就凭空消失了，只能退回双语才看得到。
void main() {
  const paragraph = '<p>正文第一段，图在段落里，长度足够让它算一个完整段落。'
      '<img src="https://cdn.example.com/inline.png" alt="插图"/></p>';

  Future<int> seed(WidgetTester tester, {
    required String html,
    required String text,
    required String viewMode,
    List<Block> extra = const [],
  }) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoTranslate', '0');
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(
        guid: 'a',
        title: 'An Article',
        url: 'https://x.com/a',
        contentHtml: '<p>${'feed body text. ' * 30}</p>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;

    final blocks = [
      Block(kind: BlockKind.paragraph, html: html, text: text),
      ...extra,
    ];
    db.saveBlocks(id, blocks, ContentSource.web);
    db.setContentSource(id, ContentSource.web);
    db.setViewMode(id, viewMode);
    db.saveTranslation(id, 0, 'zh-CN', 'h', '这是第一段的译文。', source: ContentSource.web);

    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: ReaderView(articleId: id, showHeader: false, onBack: () {}),
        ),
      ),
    ));
    // 图片在测试里必然加载失败，ArticleImage 会自动重试一次，把这段等完，
    // 否则测试结束时会留下未触发的定时器
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    addTearDown(db.close);
    return id;
  }

  testWidgets('只显示译文时，段落里的图不会被吞掉', (tester) async {
    await seed(
      tester,
      html: paragraph,
      text: '正文第一段，图在段落里，长度足够让它算一个完整段落。',
      viewMode: 'translated',
    );

    expect(tester.takeException(), isNull);
    expect(find.text('这是第一段的译文。'), findsOneWidget);
    expect(find.byType(ArticleImage), findsOneWidget);
  });

  testWidgets('双语模式下同一张图不会出现两次', (tester) async {
    await seed(
      tester,
      html: paragraph,
      text: '正文第一段，图在段落里，长度足够让它算一个完整段落。',
      viewMode: 'bilingual',
    );

    expect(tester.takeException(), isNull);
    expect(find.text('这是第一段的译文。'), findsOneWidget);
    expect(find.byType(ArticleImage), findsOneWidget);
  });

  testWidgets('表格块走自己的渲染器', (tester) async {
    await seed(
      tester,
      html: '<p>带图的段落。</p>',
      text: '带图的段落。',
      viewMode: 'translated',
      extra: const [
        Block(
          kind: BlockKind.table,
          html: '<table><tr><th>季度</th><th>营收</th></tr>'
              '<tr><td>Q1</td><td>12.4</td></tr></table>',
        ),
      ],
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Q1', findRichText: true), findsOneWidget);
    expect(find.text('12.4', findRichText: true), findsOneWidget);
  });
  testWidgets('视频块在原生阅读页显示可播放预览卡片', (tester) async {
    await seed(
      tester,
      html: '<p>带视频的段落。</p>',
      text: '带视频的段落。',
      viewMode: 'translated',
      extra: const [
        Block(
          kind: BlockKind.video,
          html: '<video src="https://cdn.example.com/v.mp4" controls=""></video>',
        ),
      ],
    );

    expect(tester.takeException(), isNull);
    expect(find.byType(ArticleVideo), findsOneWidget);
    expect(find.text('视频 · 点击播放'), findsOneWidget);
  });

  testWidgets('段落里的视频在仅译文视图下也不会消失', (tester) async {
    await seed(
      tester,
      html: '<p>正文第一段，视频在段落里，长度足够让它算一个完整段落。'
          '<video src="https://cdn.example.com/inline.mp4" controls=""></video></p>',
      text: '正文第一段，视频在段落里，长度足够让它算一个完整段落。',
      viewMode: 'translated',
    );

    expect(tester.takeException(), isNull);
    expect(find.text('这是第一段的译文。'), findsOneWidget);
    expect(find.byType(ArticleVideo), findsOneWidget);
  });

  test('内嵌播放器的 HTML 会包含 video/audio/iframe 标签', () {
    final video = buildMediaDocument(
      '<video src="https://cdn.example.com/v.mp4" poster="https://cdn.example.com/p.jpg"><source src="x"></video>',
    );
    expect(video, contains('<video controls autoplay'));
    expect(video, contains('https://cdn.example.com/v.mp4'));
    expect(video, contains('poster="https://cdn.example.com/p.jpg"'));
    final audio = buildMediaDocument('<audio><source src="https://cdn.example.com/a.mp3"></audio>');
    expect(audio, contains('<audio controls autoplay'));
    expect(audio, contains('https://cdn.example.com/a.mp3'));
    final frame = buildMediaDocument('<iframe src="https://www.youtube.com/embed/x"></iframe>');
    expect(frame, contains('https://www.youtube.com/embed/x?playsinline=1'));
    expect(frame, contains('allowfullscreen'));
  });

  test('YouTube 嵌入地址规范化：watch/shorts 转 embed 并补 playsinline', () {
    expect(
      prepareEmbedUrl('https://www.youtube.com/watch?v=abc123XYZ_-'),
      'https://www.youtube.com/embed/abc123XYZ_-?playsinline=1&rel=0&autoplay=1',
    );
    expect(
      prepareEmbedUrl('https://youtu.be/abc123XYZ_-'),
      'https://www.youtube.com/embed/abc123XYZ_-?playsinline=1&rel=0&autoplay=1',
    );
    expect(
      prepareEmbedUrl('https://www.youtube.com/embed/abc123XYZ_-'),
      'https://www.youtube.com/embed/abc123XYZ_-?playsinline=1&rel=0&autoplay=1',
    );
    expect(
      prepareEmbedUrl('https://player.bilibili.com/player.html?bvid=BV1xx'),
      'https://player.bilibili.com/player.html?bvid=BV1xx&autoplay=1',
    );
    expect(
      prepareEmbedUrl('https://www.bilibili.com/video/BV1xx?p=2'),
      'https://player.bilibili.com/player.html?bvid=BV1xx&autoplay=1',
    );
  });

}
