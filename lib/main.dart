import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'data/db.dart';
import 'services/autostart.dart';
import 'services/background_refresh.dart';
import 'services/net.dart';
import 'state/providers.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = await Db.init();
  Net.setUserAgent(kUserAgent);
  // 图片走的就是 dart:io 的 HttpClient，不接管的话不走代理、也没有浏览器 UA
  HttpOverrides.global = NetHttpOverrides();
  Net.setProxy(db.setting('proxy'));
  // Android 交给系统调度真后台更新（应用被杀掉也继续）；其余平台靠前台定时器
  unawaited(BackgroundRefresh.start(db));
  runApp(
    ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      // 开机自启动时带 --minimized：窗口一直藏在托盘里，不弹出来
      child: RssApp(startMinimized: AutoStart.wantsMinimized(args)),
    ),
  );
}
