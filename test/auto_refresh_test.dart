import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/models.dart';
import 'package:modu/data/schedule.dart';

Feed feed(int id, {int? interval, int? lastFetched, int addedAt = 0}) => Feed(
  id: id,
  url: 'https://x$id.com/feed',
  title: '源$id',
  addedAt: addedAt,
  lastFetchedAt: lastFetched,
  refreshInterval: interval,
);

void main() {
  const now = 1_700_000_000_000;
  int minAgo(int m) => now - m * 60 * 1000;

  test('跟随全局：没到间隔就不拉', () {
    final due = dueFeeds(
      feeds: [feed(1, lastFetched: minAgo(10))],
      globalMinutes: 60,
      nowMs: now,
    );
    expect(due, isEmpty);

    final due2 = dueFeeds(
      feeds: [feed(1, lastFetched: minAgo(61))],
      globalMinutes: 60,
      nowMs: now,
    );
    expect(due2.map((f) => f.id), [1]);
  });

  test('订阅单独设的间隔优先于全局', () {
    // 全局 6 小时，但这个源自己要求 15 分钟
    final due = dueFeeds(
      feeds: [feed(1, interval: 15, lastFetched: minAgo(20))],
      globalMinutes: 360,
      nowMs: now,
    );
    expect(due.map((f) => f.id), [1]);

    // 反过来：全局 15 分钟，但这个源只要 6 小时
    final due2 = dueFeeds(
      feeds: [feed(1, interval: 360, lastFetched: minAgo(20))],
      globalMinutes: 15,
      nowMs: now,
    );
    expect(due2, isEmpty);
  });

  test('订阅设成「只手动」永不自动拉', () {
    final due = dueFeeds(
      feeds: [feed(1, interval: 0, lastFetched: minAgo(9999))],
      globalMinutes: 15,
      nowMs: now,
    );
    expect(due, isEmpty);
  });

  test('全局设成只手动时，单独设了间隔的订阅仍会更新', () {
    final due = dueFeeds(
      feeds: [
        feed(1, lastFetched: minAgo(999)), // 跟随全局 → 不动
        feed(2, interval: 30, lastFetched: minAgo(31)), // 单独设定 → 该拉
      ],
      globalMinutes: 0,
      nowMs: now,
    );
    expect(due.map((f) => f.id), [2]);
  });

  test('从来没拉过的用添加时间算', () {
    final due = dueFeeds(
      feeds: [feed(1)],
      globalMinutes: 60,
      nowMs: now,
    );
    expect(due.map((f) => f.id), [1], reason: 'addedAt=0，早该拉了');
  });
}
