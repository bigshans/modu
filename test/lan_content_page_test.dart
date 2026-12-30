import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/models.dart';
import 'package:modu/services/lan_payload.dart';
import 'package:modu/services/opml.dart';
import 'package:modu/ui/lan_content_page.dart';

/// 正文 / 收藏单独一页：只列本机订阅过的源，正文逐源，收藏单独
void main() {
  Feed feed(int id, String url, {String title = 'T'}) =>
      Feed(id: id, url: url, title: title, addedAt: 0);

  OpmlEntry entry(String url, String title) => OpmlEntry(title: title, xmlUrl: url);

  LanFeed peer(String url, String title, int articles) => LanFeed(
    entry: entry(url, title),
    articles: [
      for (var i = 0; i < articles; i++) LanArticle(guid: 'g$i', title: '文章 $i'),
    ],
  );

  /// push 的 Future 要等页面关掉才完成，结果放盒子里
  Future<PickBox> open(
    WidgetTester tester, {
    required List<LanFeed> peerFeeds,
    required List<Feed> localFeeds,
  }) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final box = PickBox();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              box.value = await Navigator.of(context).push<LanContentPick>(
                MaterialPageRoute(
                  builder: (_) => LanContentPickPage(
                    peerFeeds: peerFeeds,
                    localFeeds: localFeeds,
                  ),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return box;
  }

  testWidgets('只列本机订阅过的源，正文逐源勾，收藏单独开关', (tester) async {
    final box = await open(
      tester,
      peerFeeds: [
        peer('https://a.com/feed', 'A', 2),
        peer('https://not-mine.com/feed', '没订阅的', 1),
      ],
      localFeeds: [feed(1, 'https://a.com/feed')],
    );

    expect(find.text('A'), findsOneWidget);
    expect(find.text('没订阅的'), findsNothing, reason: '没有订阅就没有地方挂文章');
    expect(find.textContaining('可以带过来 2 篇文章（1 个订阅）'), findsOneWidget);
    expect(find.text('同步收藏'), findsOneWidget);

    // 取消正文，只留收藏
    await tester.tap(find.text('A'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已选 0'), findsOneWidget);
    expect(find.text('只合并收藏'), findsOneWidget);
    await tester.tap(find.text('合并选中的'));
    await tester.pumpAndSettle();

    expect(box.value!.contentUrls, isEmpty);
    expect(box.value!.starred, isTrue);
  });

  testWidgets('正文照旧勾着时可以单独关掉收藏', (tester) async {
    final box = await open(
      tester,
      peerFeeds: [peer('https://a.com/feed', 'A', 2)],
      localFeeds: [feed(1, 'https://a.com/feed')],
    );

    await tester.tap(find.text('同步收藏'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合并选中的'));
    await tester.pumpAndSettle();

    expect(box.value!.contentUrls, {'https://a.com/feed'});
    expect(box.value!.starred, isFalse);
  });

  testWidgets('本机没有对应订阅时给出提示，全关掉后确认不可用', (tester) async {
    await open(
      tester,
      peerFeeds: [peer('https://not-mine.com/feed', '没订阅的', 1)],
      localFeeds: const [],
    );

    expect(find.textContaining('先同步订阅'), findsOneWidget);
    // 没有可落的文章，收藏开关也不显示，确认按钮不可用
    expect(find.text('同步收藏'), findsNothing);
    final button = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(button.onPressed, isNull);
  });
}

class PickBox {
  LanContentPick? value;
}
