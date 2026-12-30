import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/lan_payload.dart';
import 'package:modu/services/lan_sync.dart';
import 'package:modu/services/opml.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/lan_sync_page.dart';
import 'package:sqlite3/sqlite3.dart';

/// 假网络层：只回一份固定清单，不碰 HTTP
class FakeApi extends LanSyncApi {
  FakeApi(this.entries, {this.bundle});

  final List<OpmlEntry> entries;

  /// 想带文章时直接给整份载荷
  final LanBundle? bundle;
  final applied = <List<LanFeed>>[];
  final contentApplied = <LanContentPick>[];
  final settingsApplied = <Map<String, String>>[];
  final disconnects = <String>[];
  final pings = <String>[];
  int offers = 0;

  /// ping 的返回：默认通，12ms
  ({bool ok, int ms}) pingResult = (ok: true, ms: 12);

  @override
  Future<LanBundle> fetchBundle(String url) async => bundle ?? LanBundle.fromEntries(entries);

  @override
  Future<void> offer(String url, Db db, {String? shareUrl}) async => offers++;

  @override
  Future<void> disconnect(String url) async => disconnects.add(url);

  @override
  Future<({bool ok, int ms})> ping(String url) async {
    pings.add(url);
    return pingResult;
  }

  @override
  ImportResult applySubscriptions(Db db, List<LanFeed> feeds) {
    applied.add(feeds);
    return ImportResult(added: feeds.length, skipped: 0);
  }

  @override
  ({int added, int updated}) applyContent(Db db, List<LanFeed> feeds, LanContentPick pick) {
    contentApplied.add(pick);
    return (added: 0, updated: 0);
  }

  @override
  int applySettings(Db db, Map<String, String> settings) {
    settingsApplied.add(Map<String, String>.from(settings));
    return settings.length;
  }
}

void main() {
  OpmlEntry entry(String url, String title, {int? at}) =>
      OpmlEntry(title: title, xmlUrl: url, updatedAt: at);

  Future<void> pumpPage(WidgetTester tester, Db db, LanSyncApi api) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // 进页面会自动起同步服务（真实 socket），必须在 runAsync 里等它启动
    await tester.runAsync(() async {
      await tester.pumpWidget(ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: MaterialApp(home: LanSyncPage(api: api)),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    // 测试结束时把页面拆掉，顺手停掉那个 socket
    addTearDown(() => tester.pumpWidget(const SizedBox()));
  }

  Future<void> connect(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField).first, 'http://192.168.1.5:8080/xyz');
    await tester.tap(find.text('连接并挑选'));
    await tester.pumpAndSettle();
  }

  testWidgets('扫描端连上后自动弹出挑选页，设备仍列在列表里，并把自己的清单递过去', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.addFeed(url: 'https://a.com/feed', title: 'A');
    final at = db.feeds().single.updatedAt;

    final api = FakeApi([entry('https://a.com/feed', 'A', at: at)]);
    await pumpPage(tester, db, api);
    await connect(tester);

    // 连上直接进挑选页
    expect(find.textContaining('来自 192.168.1.5 的订阅'), findsOneWidget);
    expect(api.offers, 1, reason: '对方那边也要出现这台设备');

    // 收下之后回到主页面，设备还在「已连接设备」里
    expect(find.textContaining('本机都有了'), findsOneWidget);
    expect(find.text('导入 0 个'), findsOneWidget);

    // 仍然可以手动勾
    await tester.tap(find.text('A').first);
    await tester.pumpAndSettle();
    expect(find.text('导入 1 个'), findsOneWidget);

    await tester.tap(find.text('收下选中的'));
    await tester.pumpAndSettle();
    expect(api.applied, hasLength(1));
    expect(api.applied.single.single.url, 'https://a.com/feed');
    expect(find.text('已连接设备 · 1'), findsOneWidget);
    db.close();
  });

  testWidgets('对方没有订阅时也进页面，界面不塌', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.addFeed(url: 'https://mine.com/feed', title: '我的');

    final api = FakeApi(const []);
    await pumpPage(tester, db, api);
    await connect(tester);

    // 自动弹出的挑选页：对方没有订阅也不能塌
    expect(find.text('对方还没有订阅'), findsOneWidget);
    expect(find.textContaining('导入 0 个'), findsOneWidget);

    // 返回后设备还在，消息也还在
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已连上 192.168.1.5（0 个订阅）'), findsOneWidget);
    expect(find.text('已连接设备 · 1'), findsOneWidget);
    db.close();
  });

  testWidgets('被扫码端：不自动弹窗，只列出连上的设备，可挑选/关闭', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.addFeed(url: 'https://mine.com/feed', title: '我的');

    final api = FakeApi(const []);
    await pumpPage(tester, db, api);

    final state = tester.state(find.byType(LanSyncPage)) as dynamic;
    state.debugOffer(LanOffer(
      address: '192.168.1.7',
      feeds: LanBundle.fromEntries([entry('https://a.com/feed', 'A'), entry('https://b.com/feed', 'B')]).feeds,
    ));
    state.debugOffer(LanOffer(
      address: '192.168.1.9',
      feeds: LanBundle.fromEntries([entry('https://c.com/feed', 'C')]).feeds,
    ));
    await tester.pumpAndSettle();

    // 没有任何挑选页自动弹出
    expect(find.text('挑选订阅'), findsNothing);
    expect(find.text('已连接设备 · 2'), findsOneWidget);
    expect(find.text('192.168.1.7'), findsOneWidget);
    expect(find.textContaining('2 个订阅 ·'), findsOneWidget);

    // 关掉一台
    await tester.tap(find.byIcon(Icons.close_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text('已连接设备 · 1'), findsOneWidget);

    // 点「挑选」进挑选页，收下勾中的
    await tester.tap(find.text('订阅').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('来自 192.168.1.9 的订阅'), findsOneWidget);
    await tester.tap(find.text('收下选中的'));
    await tester.pumpAndSettle();

    expect(api.applied, hasLength(1));
    expect(api.applied.single.single.url, 'https://c.com/feed');
    expect(find.textContaining('收下 1 个订阅'), findsOneWidget);
    db.close();
  });

  testWidgets('关掉设备会同时通知对方（双向）', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final api = FakeApi(const []);
    await pumpPage(tester, db, api);

    final state = tester.state(find.byType(LanSyncPage)) as dynamic;
    state.debugOffer(LanOffer(
      address: '192.168.1.7',
      feeds: LanBundle.fromEntries([entry('https://a.com/feed', 'A')]).feeds,
      shareUrl: 'http://192.168.1.7:8080/abc123',
    ));
    await tester.pumpAndSettle();
    expect(find.text('已连接设备 · 1'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded).first);
    await tester.pumpAndSettle();

    expect(find.text('已连接设备 · 1'), findsNothing);
    expect(api.disconnects, ['http://192.168.1.7:8080/abc123']);
    db.close();
  });

  testWidgets('每台设备显示连通性，能手动重测', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final api = FakeApi(const []);
    await pumpPage(tester, db, api);

    final state = tester.state(find.byType(LanSyncPage)) as dynamic;
    state.debugOffer(LanOffer(
      address: '192.168.1.7',
      feeds: LanBundle.fromEntries([entry('https://a.com/feed', 'A')]).feeds,
      shareUrl: 'http://192.168.1.7:8080/abc123',
    ));
    await tester.pumpAndSettle();

    // 连上后自动测一次
    expect(api.pings, ['http://192.168.1.7:8080/abc123']);
    expect(find.textContaining('✓ 12ms'), findsOneWidget);

    // 点一下重新测：这次不通 → 直接移除，不再留着
    api.pingResult = (ok: false, ms: 5000);
    await tester.tap(find.byTooltip('测试连通性'));
    await tester.pumpAndSettle();
    expect(api.pings, hasLength(2));
    expect(find.text('已连接设备 · 0'), findsOneWidget);
    expect(find.textContaining('连不上，已从列表移除'), findsOneWidget);
    db.close();
  });

  testWidgets('没有分享地址的设备不显示测试按钮', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final api = FakeApi(const []);
    await pumpPage(tester, db, api);

    final state = tester.state(find.byType(LanSyncPage)) as dynamic;
    state.debugOffer(LanOffer(
      address: '192.168.1.8',
      feeds: LanBundle.fromEntries([entry('https://a.com/feed', 'A')]).feeds,
    ));
    await tester.pumpAndSettle();

    expect(api.pings, isEmpty);
    expect(find.byTooltip('测试连通性'), findsNothing);
    db.close();
  });

  testWidgets('对方关掉应用后，这台设备会自动从列表消失', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final api = FakeApi(const []);
    await pumpPage(tester, db, api);

    final state = tester.state(find.byType(LanSyncPage)) as dynamic;
    state.debugOffer(LanOffer(
      address: '192.168.1.7',
      feeds: LanBundle.fromEntries([entry('https://a.com/feed', 'A')]).feeds,
      shareUrl: 'http://192.168.1.7:8080/abc123',
    ));
    await tester.pumpAndSettle();
    expect(find.text('已连接设备 · 1'), findsOneWidget);

    // 对方关掉了应用：一轮巡检就把它摘掉
    api.pingResult = (ok: false, ms: 5);
    state.debugCheckPeers();
    await tester.pumpAndSettle();
    expect(find.text('已连接设备 · 0'), findsOneWidget);
    expect(find.textContaining('连不上，已从列表移除'), findsOneWidget);
    db.close();
  });

  testWidgets('内容单独一页：设备行上的「内容」只同步正文和收藏', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.addFeed(url: 'https://a.com/feed', title: 'A');

    final api = FakeApi(
      [OpmlEntry(title: 'A', xmlUrl: 'https://a.com/feed')],
      bundle: LanBundle(feeds: [
        LanFeed(
          entry: OpmlEntry(title: 'A', xmlUrl: 'https://a.com/feed'),
          articles: const [LanArticle(guid: 'g1', title: 'T1', read: true)],
        ),
      ]),
    );
    await pumpPage(tester, db, api);
    await connect(tester);

    // 自动弹出的是订阅页，先取消
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('已连接设备 · 1'), findsOneWidget);
    expect(find.text('内容'), findsOneWidget);

    await tester.tap(find.text('内容'));
    await tester.pumpAndSettle();
    expect(find.textContaining('正文和收藏'), findsOneWidget);
    expect(find.text('同步收藏'), findsOneWidget);
    await tester.tap(find.text('合并选中的'));
    await tester.pumpAndSettle();

    expect(api.contentApplied, hasLength(1));
    expect(api.contentApplied.single.contentUrls, {'https://a.com/feed'});
    expect(api.contentApplied.single.starred, isTrue);
    expect(api.applied, isEmpty, reason: '内容页不动订阅');
    db.close();
  });

  testWidgets('设置单独一页：按项采用对方设置', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('themeMode', 'light');
    db.setSetting('proxy', '127.0.0.1:1080');
    db.addFeed(url: 'https://a.com/feed', title: 'A');

    final api = FakeApi(
      const [],
      bundle: const LanBundle(
        feeds: [],
        settings: {
          'themeMode': 'dark',
          'proxy': '127.0.0.1:7890',
          'readerFont': 'serif',
        },
      ),
    );
    await pumpPage(tester, db, api);
    await connect(tester);

    // 自动弹出的是订阅页，取消回到设备列表
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.textContaining('3 项设置'), findsOneWidget);

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('同步设置'), findsOneWidget);
    expect(find.textContaining('本机 浅色 → 对方 深色'), findsOneWidget);
    // 代理值不展示具体密钥类内容，普通设置直接显示
    expect(find.textContaining('本机 127.0.0.1:1080 → 对方 127.0.0.1:7890'), findsOneWidget);

    await tester.tap(find.text('采用选中的'));
    await tester.pumpAndSettle();
    expect(api.settingsApplied, hasLength(1));
    expect(api.settingsApplied.single.keys,
        containsAll(['themeMode', 'proxy', 'readerFont']));
    expect(find.textContaining('已采用对方 3 项设置'), findsOneWidget);
    db.close();
  });

  testWidgets('一直通着的设备不会被巡检误删', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final api = FakeApi(const []);
    await pumpPage(tester, db, api);

    final state = tester.state(find.byType(LanSyncPage)) as dynamic;
    state.debugOffer(LanOffer(
      address: '192.168.1.7',
      feeds: LanBundle.fromEntries([entry('https://a.com/feed', 'A')]).feeds,
      shareUrl: 'http://192.168.1.7:8080/abc123',
    ));
    await tester.pumpAndSettle();

    for (var i = 0; i < 3; i++) {
      state.debugCheckPeers();
      await tester.pumpAndSettle();
    }
    expect(find.text('已连接设备 · 1'), findsOneWidget);
    expect(api.pings.length, greaterThanOrEqualTo(4), reason: '连上测一次 + 巡检三次');
    db.close();
  });
}
