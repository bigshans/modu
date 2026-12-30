import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/models.dart';
import 'package:modu/services/lan_payload.dart';
import 'package:modu/services/opml.dart';
import 'package:modu/ui/lan_peer_page.dart';

/// 连上对方之后的挑订阅界面：只挑「收下哪些」
class PickerBox {
  List<LanFeed>? value;
}

void main() {
  Feed feed(int id, String url, String title, {int? updatedAt, String? folder}) => Feed(
        id: id,
        url: url,
        title: title,
        addedAt: 0,
        updatedAt: updatedAt ?? 0,
        folder: folder,
      );

  OpmlEntry entry(String url, String title, {String? folder, int? at}) =>
      OpmlEntry(title: title, xmlUrl: url, folder: folder, updatedAt: at);

  /// push 的 Future 要等用户点完才完成，所以结果放盒子里，页面先开出来
  Future<PickerBox> open(
    WidgetTester tester, {
    List<OpmlEntry> peer = const [],
    List<LanFeed>? peerFeeds,
    required List<Feed> local,
    String title = '挑选订阅',
    String? note,
  }) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final box = PickerBox();
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async {
            box.value = await Navigator.of(context).push<List<LanFeed>>(
              MaterialPageRoute(
                builder: (_) => LanPeerPickPage(
                  peerFeeds: peerFeeds ?? LanBundle.fromEntries(peer).feeds,
                  localFeeds: local,
                  title: title,
                  note: note,
                ),
              ),
            );
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return box;
  }

  testWidgets('默认只勾会变化的，可以逐条改，没有「推给对方」这种选项', (tester) async {
    await open(
      tester,
      peer: [
        entry('https://new.com/feed', '新的', folder: '科技'),
        entry('https://newer.com/feed', '对方改名', at: 5000),
        entry('https://same.com/feed', '一样', at: 1000),
      ],
      local: [
        feed(1, 'https://newer.com/feed', '旧名', updatedAt: 1000),
        feed(2, 'https://same.com/feed', '一样', updatedAt: 1000),
        feed(3, 'https://mine.com/feed', '只有我有'),
      ],
    );

    expect(find.text('挑选订阅'), findsOneWidget);
    expect(find.textContaining('对方 3 个订阅'), findsOneWidget);
    expect(find.textContaining('1 个对方改得更晚'), findsOneWidget);

    // 三态标记
    expect(find.text('新'), findsOneWidget);
    expect(find.text('对方更新'), findsOneWidget);
    expect(find.text('已订阅'), findsOneWidget);

    // 只出现一栏，且没有推送相关的字样
    expect(find.textContaining('收下哪些'), findsOneWidget);
    expect(find.textContaining('推'), findsNothing);
    expect(find.textContaining('对方没有'), findsNothing);

    // 默认「新的 + 对方更新的」= 2
    expect(find.text('导入 2 个'), findsOneWidget);

    await tester.tap(find.text('全不选'));
    await tester.pumpAndSettle();
    expect(find.text('导入 0 个'), findsOneWidget);

    await tester.tap(find.text('一样'));
    await tester.pumpAndSettle();
    expect(find.text('导入 1 个'), findsOneWidget);
  });

  testWidgets('确认后返回勾中的条目，两边一致时给出提示但仍可手动勾', (tester) async {
    final box = await open(
      tester,
      peer: [
        entry('https://new.com/feed', '新的'),
        entry('https://same.com/feed', '一样', at: 1000),
      ],
      local: [feed(1, 'https://same.com/feed', '一样', updatedAt: 1000)],
      title: '对方发来的订阅',
      note: '对方连上了你的分享地址。',
    );

    expect(find.text('对方发来的订阅'), findsOneWidget);
    expect(find.text('对方连上了你的分享地址。'), findsOneWidget);

    await tester.tap(find.text('收下选中的'));
    await tester.pumpAndSettle();
    expect(box.value!.map((f) => f.url), ['https://new.com/feed']);

    // 全选后确认
    await open(
      tester,
      peer: [entry('https://same.com/feed', '一样', at: 1000)],
      local: [feed(1, 'https://same.com/feed', '一样', updatedAt: 1000)],
    );
    expect(find.textContaining('本机都有了'), findsOneWidget);
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('导入 1 个'), findsOneWidget);
  });

  testWidgets('搜索过滤；取消返回 null', (tester) async {
    await open(
      tester,
      peer: [
        entry('https://a.com/feed', '少数派'),
        entry('https://b.com/feed', 'Rust Blog'),
      ],
      local: const [],
    );

    await tester.enterText(find.byType(TextField), 'rust');
    await tester.pumpAndSettle();
    expect(find.text('Rust Blog'), findsOneWidget);
    expect(find.text('少数派'), findsNothing);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('挑选订阅'), findsNothing);
  });

  test('对方没带时间戳（别的阅读器导出）不算更新', () {
    final row = IncomingRow(
      feed: LanBundle.fromEntries([entry('https://x.com/feed', 'X')]).feeds.single,
      local: feed(1, 'https://x.com/feed', 'X', updatedAt: 1),
    );
    expect(row.isNewer, isFalse);
  });
}
