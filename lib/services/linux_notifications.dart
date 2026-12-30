import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Linux 桌面通知，直接走 org.freedesktop.Notifications 的 D-Bus 接口。
///
/// 不用 flutter_local_notifications 的 Linux 实现：它把 version.json 里的
/// app_name（也就是 Dart 包名 `modu`）当通知头上的应用名，插件没有地方改，
/// KDE 的通知头就直接显示成「modu」了。这里自己发，应用名用「墨读RSS」。
class LinuxNotifications {
  LinuxNotifications._();

  static const appName = '墨读RSS';
  static const _dest = 'org.freedesktop.Notifications';
  static const _path = '/org/freedesktop/Notifications';
  static const _iface = 'org.freedesktop.Notifications';

  static DBusRemoteObject? _object;
  static StreamSubscription<DBusSignal>? _actionSub;

  /// 上一条通知在系统里的 id：下一条带上它，系统就会原地替换而不是堆一摞
  static int? _lastId;

  static VoidCallback? _onOpen;

  /// 通知图标：跟着可执行文件走（打包后是 /opt/modu/data/flutter_assets/...）
  static String iconPath() {
    final dir = p.dirname(Platform.resolvedExecutable);
    return p.join(dir, 'data', 'flutter_assets', 'assets', 'icon', 'icon.png');
  }

  static Future<bool> init({VoidCallback? onOpen}) async {
    _onOpen = onOpen;
    try {
      // 后台更新里可能重复调用 init：已经连上就不再建新的
      if (_object != null) return true;
      final client = DBusClient.session();
      final object = DBusRemoteObject(
        client,
        name: _dest,
        path: DBusObjectPath(_path),
      );
      // 用户点通知时系统发 ActionInvoked(id, key)，key 是 default 就是点了正文
      _actionSub = DBusRemoteObjectSignalStream(
        object: object,
        interface: _iface,
        name: 'ActionInvoked',
      ).listen((signal) {
        if (signal.signature != DBusSignature('us')) return;
        final id = (signal.values[0] as DBusUint32).value;
        final key = (signal.values[1] as DBusString).value;
        if (id == _lastId && key == 'default') _onOpen?.call();
      }, onError: (Object e) => debugPrint('[notify] 监听点击失败：$e'));
      _object = object;
      return true;
    } catch (e) {
      debugPrint('[notify] Linux 通知初始化失败：$e');
      return false;
    }
  }

  /// 组装 Notify 调用参数（拆成纯函数方便测试）
  @visibleForTesting
  static List<DBusValue> notifyArgs({
    required String title,
    required String body,
    required String icon,
    int replacesId = 0,
  }) => <DBusValue>[
    const DBusString(appName),
    DBusUint32(replacesId),
    DBusString(icon),
    DBusString(title),
    DBusString(body),
    DBusArray.string(const ['default', '打开']),
    DBusDict.stringVariant(const {
      'desktop-entry': DBusString('modu.desktop'),
    }),
    // -1 = 用通知服务自己的默认过期时间
    const DBusInt32(-1),
  ];

  static Future<void> show({
    required String title,
    required String body,
  }) async {
    final object = _object;
    if (object == null) return;
    final file = iconPath();
    final icon = File(file).existsSync() ? file : 'modu';
    final result = await object.callMethod(
      _iface,
      'Notify',
      notifyArgs(
        title: title,
        body: body,
        icon: icon,
        replacesId: _lastId ?? 0,
      ),
      replySignature: DBusSignature('u'),
    );
    _lastId = result.returnValues[0].asUint32();
  }

  /// 测试清理用
  @visibleForTesting
  static Future<void> debugReset() async {
    await _actionSub?.cancel();
    _actionSub = null;
    _object = null;
    _lastId = null;
    _onOpen = null;
  }
}
