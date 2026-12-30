import 'models.dart';

/// 算出这一轮该更新哪些订阅。
/// 每个订阅可以单独设间隔（0 = 只手动，null = 跟随全局）；全局 0 表示默认不自动更新。
///
/// 放在 data 层而不是 state 里，是因为后台隔离（WorkManager）也要用同一套规则，
/// 那边不该碰 riverpod。
List<Feed> dueFeeds({
  required List<Feed> feeds,
  required int globalMinutes,
  required int nowMs,
}) {
  final due = <Feed>[];
  for (final f in feeds) {
    final minutes = f.refreshInterval ?? globalMinutes;
    if (minutes <= 0) continue;
    final last = f.lastFetchedAt ?? f.addedAt;
    if (nowMs - last >= minutes * 60 * 1000) due.add(f);
  }
  return due;
}

/// 定时更新的默认间隔（分钟）。0 = 只手动。
const kDefaultRefreshMinutes = 60;
