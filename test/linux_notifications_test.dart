import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/services/linux_notifications.dart';

void main() {
  test('Notify 调用的应用名是墨读RSS，不是包名 modu', () {
    final args = LinuxNotifications.notifyArgs(
      title: '有 2 篇新文章',
      body: '科技日报',
      icon: '/opt/modu/data/flutter_assets/assets/icon/icon.png',
    );

    // 第 1 个参数就是通知头上的应用名
    expect((args[0] as DBusString).value, '墨读RSS');
    expect((args[3] as DBusString).value, '有 2 篇新文章');
    expect((args[4] as DBusString).value, '科技日报');
    // 占位符 0 = 新通知；图标用打包后的路径
    expect((args[1] as DBusUint32).value, 0);
    expect(
      (args[2] as DBusString).value,
      '/opt/modu/data/flutter_assets/assets/icon/icon.png',
    );
    // 默认动作 default + 中文按钮名，点通知时系统回 ActionInvoked
    expect((args[5] as DBusArray).children.map((v) => (v as DBusString).value), [
      'default',
      '打开',
    ]);
    // KDE 靠 desktop-entry 认这是哪个应用
    final hints = (args[6] as DBusDict).mapStringVariant();
    expect((hints['desktop-entry'] as DBusString).value, 'modu.desktop');
    expect((args[7] as DBusInt32).value, -1);
  });

  test('替换上一条时带 replaces_id', () {
    final args = LinuxNotifications.notifyArgs(
      title: 't',
      body: 'b',
      icon: 'modu',
      replacesId: 42,
    );
    // replaces_id 在参数位置 1
    expect(args[1], isA<DBusUint32>());
    expect((args[1] as DBusUint32).value, 42);
  });
}
