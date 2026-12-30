import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/feed_service.dart';
import 'package:modu/data/models.dart';
import 'package:modu/services/notifications.dart';
import 'package:modu/state/providers.dart';
import 'package:sqlite3/sqlite3.dart';

class FakeService extends FeedService {
  FakeService(super.db, {this.howMany = 2});

  final int howMany;
  int calls = 0;

  @override
  Future<List<FeedRefreshResult>> refreshFeeds(List<Feed> feeds, {int concurrency = 4}) async {
    calls++;
    final inserted = <int>[];
    for (var i = 0; i < howMany; i++) {
      db.insertArticles(
        feeds.first.id,
        [ParsedItem(guid: 'x-$calls-$i', title: '又来一篇 $calls-$i')],
        now: () => DateTime.now().millisecondsSinceEpoch,
        onInserted: inserted.add,
      );
    }
    return [
      for (final f in feeds)
        FeedRefreshResult(feedId: f.id, added: inserted.length, addedIds: inserted),
    ];
  }
}

void main() {
  late Db db;
  late FakeService service;
  late List<(int, List<String>)> shown;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    db.addFeed(url: 'https://x.com/f', title: '科技日报');
    service = FakeService(db);
    shown = [];
    Notifications.debugOnShow = (added, feeds) => shown.add((added, feeds));
  });

  tearDown(() {
    Notifications.debugOnShow = null;
    db.close();
  });

  ProviderContainer make() {
    final container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      feedServiceProvider.overrideWithValue(service),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  test('后台自动更新有新文章 → 发一次通知', () async {
    final container = make();
    await container.read(syncProvider.notifier).refreshFeeds(
          db.feeds(),
          quiet: true,
        );
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(shown, hasLength(1));
    expect(shown.single.$1, 2);
    expect(shown.single.$2, ['科技日报']);
  });

  test('手动刷新不提醒', () async {
    final container = make();
    await container.read(syncProvider.notifier).refreshScope();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(service.calls, 1);
    expect(shown, isEmpty, reason: '用户自己点的刷新不该弹通知');
  });

  test('关掉通知开关就不发', () async {
    final container = make();
    container.read(notifyUpdatesProvider.notifier).set(false);
    await container.read(syncProvider.notifier).refreshFeeds(
          db.feeds(),
          quiet: true,
        );
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(shown, isEmpty);
  });

  test('没有新文章就不发', () async {
    service = FakeService(db, howMany: 0);
    final container = make();
    await container.read(syncProvider.notifier).refreshFeeds(
          db.feeds(),
          quiet: true,
        );
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(shown, isEmpty);
  });
}
