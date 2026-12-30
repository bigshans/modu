import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'linux_notifications.dart';

/// 新文章的桌面/手机通知。
///
/// 只用于**后台自动更新**：用户自己点刷新（下拉、按钮、快捷键）不算，
/// 那时候他正看着界面，再弹一条通知纯属打扰。
class Notifications {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  /// 点通知时把窗口叫回来
  static VoidCallback? onOpen;

  /// 测试用：记下本该发出去的通知
  @visibleForTesting
  static void Function(int added, List<String> feeds)? debugOnShow;

  static Future<void> init({VoidCallback? onOpen}) async {
    Notifications.onOpen = onOpen;
    if (kIsWeb) return;
    // Linux 自己发 D-Bus 通知：插件那边应用名只能显示成包名 modu
    if (Platform.isLinux) {
      _ready = await LinuxNotifications.init(onOpen: onOpen);
      return;
    }
    try {
      final darwin = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      await _plugin.initialize(
        settings: InitializationSettings(
          android: const AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: darwin,
          macOS: darwin,
          linux: const LinuxInitializationSettings(defaultActionName: '打开'),
          windows: const WindowsInitializationSettings(
            appName: '墨读RSS',
            appUserModelId: 'MoDu.Rss.Reader',
            guid: 'd7f0c9e2-5f4a-4c25-9a8e-1a2b3c4d5e6f',
          ),
        ),
        onDidReceiveNotificationResponse: (_) => onOpen?.call(),
      );
      _ready = true;
      // 应用是从这条通知冷启动的：插件不会替我们回调，只能自己查一次
      try {
        final launch = await _plugin.getNotificationAppLaunchDetails();
        if (launch?.didNotificationLaunchApp ?? false) onOpen?.call();
      } catch (e) {
        debugPrint('[notify] 读取启动来源失败：$e');
      }
    } catch (e) {
      debugPrint('[notify] 初始化失败：$e');
      _ready = false;
    }
  }

  /// 第一次开启通知时向系统要权限（Android 13+ / iOS / macOS）
  static Future<void> requestPermission() async {
    if (!_ready || kIsWeb) return;
    try {
      if (Platform.isAndroid) {
        await _plugin
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
            ?.requestNotificationsPermission();
      } else if (Platform.isIOS) {
        await _plugin
            .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
            ?.requestPermissions(alert: true, badge: true, sound: true);
      } else if (Platform.isMacOS) {
        await _plugin
            .resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>()
            ?.requestPermissions(alert: true, badge: true, sound: true);
      }
    } catch (e) {
      debugPrint('[notify] 申请权限失败：$e');
    }
  }

  /// 后台更新有新文章时提示一次（合并成一条，不按订阅刷屏）
  static Future<void> showNewArticles({
    required int added,
    List<String> feeds = const [],
  }) async {
    debugOnShow?.call(added, feeds);
    if (!_ready || added <= 0 || kIsWeb) return;
    final title = added == 1 ? '有 1 篇新文章' : '有 $added 篇新文章';
    final body = switch (feeds) {
      [] => '点开墨读RSS看看',
      [final one] => one,
      [final a, final b] => '$a、$b',
      _ => '${feeds.take(3).join('、')} 等 ${feeds.length} 个订阅',
    };

    if (Platform.isLinux) {
      try {
        await LinuxNotifications.show(title: title, body: body);
      } catch (e) {
        debugPrint('[notify] 发送通知失败：$e');
      }
      return;
    }

    try {
      await _plugin.show(
        id: 1,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'new_articles',
            '新文章',
            channelDescription: '订阅有更新时提醒',
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
          ),
          iOS: DarwinNotificationDetails(),
          macOS: DarwinNotificationDetails(),
          linux: LinuxNotificationDetails(),
          windows: WindowsNotificationDetails(),
        ),
      );
    } catch (e) {
      debugPrint('[notify] 发送通知失败：$e');
    }
  }
}
