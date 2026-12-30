import 'dart:async';
import 'dart:io';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:workmanager/workmanager.dart';

import '../data/db.dart';
import '../data/feed_service.dart';
import '../data/schedule.dart';
import 'net.dart';
import 'notifications.dart';

/// Android 的真后台更新。
///
/// 前台那个「每分钟看一眼」的 [Timer] 只在进程活着时有效；手机锁屏、切后台
/// 一段时间后系统会把进程冻结/杀掉，定时器也就没了。这里改用 WorkManager：
/// 由系统按周期唤醒我们（最短 15 分钟一次），醒来后按每个订阅自己的间隔
/// 挑出到期的才拉，拉完发通知。应用被杀、手机重启都不影响系统继续调度
///（前提是没被国产 ROM 的省电策略额外掐掉）。
///
/// 后端逻辑全在 Dart 里，所以后台隔离复用同一套 [Db] + [FeedService]，
/// 不重复实现解析/入库。
class BackgroundRefresh {
  BackgroundRefresh._();

  /// 传给 Dart 回调的任务名
  static const taskName = 'modu.refreshFeeds';

  /// WorkManager 的唯一任务名（重复注册靠它去重）
  static const uniqueName = 'modu-periodic-refresh';

  /// 系统允许的最短周期就是 15 分钟；设置里的间隔靠 dueFeeds 在里面再过滤
  static const tickMinutes = 15;

  /// iOS/桌面不在这里管。
  static bool get supported => !kIsWeb && Platform.isAndroid;

  /// 注册周期任务（应用每次启动都调，幂等）
  static Future<void> start(Db db) async {
    if (!supported) return;
    try {
      await Workmanager().initialize(callbackDispatcher);
      await Workmanager().registerPeriodicTask(
        uniqueName,
        taskName,
        // 「15 分钟」是系统给的下限，实际触发时间由系统按电量/网络/使用频率
        // 决定，可能更晚——所以这里只当作「检查一次」的机会，不是精确闹钟。
        frequency: const Duration(minutes: tickMinutes),
        constraints: Constraints(networkType: NetworkType.connected),
        // update：已经注册过就改成新规格，不清掉正在跑的那一次
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        inputData: {if (db.filePath != null) 'dbPath': db.filePath},
      );
    } catch (e, s) {
      debugPrint('[bg] 注册后台更新失败：$e\n$s');
    }
  }

  /// 后台隔离里真正干活的那一段。
  ///
  /// 刻意只依赖 data 层 + 网络 + 通知：不碰 riverpod、不碰 UI、不在后台翻译
  ///（翻译要额外网络请求，系统给的时间片很短，留给前台更稳）。
  /// 返回这一轮新增的文章数，方便测试和日志。
  static Future<int> run(Db db, {DateTime? now}) async {
    final at = now ?? DateTime.now();

    // 后台隔离里 Net 也要自己配一遍：代理、UA 都是 isolate 内的静态状态
    Net.setUserAgent(kUserAgent);
    Net.setProxy(db.setting('proxy'));

    final globalMinutes =
        int.tryParse(db.setting('refreshInterval') ?? '') ?? kDefaultRefreshMinutes;
    final due = dueFeeds(
      feeds: db.feeds(),
      globalMinutes: globalMinutes,
      nowMs: at.millisecondsSinceEpoch,
    );
    if (due.isEmpty) {
      debugPrint('[bg] 没有到期的订阅（全局 $globalMinutes 分钟）');
      return 0;
    }

    final service = FeedService(db);
    final results = await service.refreshFeeds(due);
    final added = results.fold<int>(0, (n, r) => n + r.added);

    if (added > 0 && (db.setting('notifyUpdates') ?? '1') == '1') {
      final titles = [for (final r in results) if (r.added > 0) db.feed(r.feedId)?.title];
      await Notifications.init();
      await Notifications.showNewArticles(
        added: added,
        feeds: [for (final t in titles) ?t],
      );
    }

    debugPrint('[bg] 检查 ${due.length} 个订阅，新增 $added 篇');
    return added;
  }
}

/// WorkManager 的入口。必须是顶层函数并带上这个 pragma，否则 release 包里会被
/// tree-shake 掉，回调变成空指针。
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    if (taskName != BackgroundRefresh.taskName) return true;

    // 后台是另一个 Flutter engine + 另一个 Dart 隔离：插件要在这一侧登记一次，
    // 原生侧（path_provider / 通知）才接得上
    DartPluginRegistrant.ensureInitialized();
    debugPrint('[bg] 后台任务被唤醒：$taskName');

    try {
      final path = inputData?['dbPath'] as String?;
      final db = (path != null && path.isNotEmpty) ? Db.openAt(path) : await Db.init();
      debugPrint('[bg] 打开数据库：${db.filePath}');
      await BackgroundRefresh.run(db);
    } catch (e, s) {
      // 返回 false 会让 WorkManager 按退避策略重试；订阅源本身坏了重试也没用，
      // 下一轮周期照样会来，所以这里吞掉异常只记日志。
      debugPrint('[bg] 后台更新失败：$e\n$s');
    }
    return true;
  });
}
