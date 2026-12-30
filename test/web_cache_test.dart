import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/web_cache.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  tearDown(() {
    WebCache.debugIsLinux = null;
    WebCache.debugUsage = null;
    WebCache.debugClear = null;
  });

  test('只统计 WebKit 的网站数据和缓存目录，不算应用自己的数据库/图标', () async {
    final tmp = Directory.systemTemp.createTempSync('modu-webcache-');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    final data = Directory('${tmp.path}/data')..createSync(recursive: true);
    final cache = Directory('${tmp.path}/cache')..createSync(recursive: true);

    // 应用自己的数据：不能被算进网页缓存
    File('${data.path}/rss_reader.db').writeAsBytesSync(List.filled(4096, 1));
    File('${data.path}/tray_icon.png').writeAsBytesSync(List.filled(1024, 1));
    Directory('${data.path}/feed_icons').createSync();
    File('${data.path}/feed_icons/a.img').writeAsBytesSync(List.filled(2048, 1));

    // WebKit 网站数据
    Directory('${data.path}/localstorage').createSync();
    File('${data.path}/localstorage/https_example.com_0.localstorage')
        .writeAsBytesSync(List.filled(1000, 1));
    Directory('${data.path}/databases/indexeddb/v1/x').createSync(recursive: true);
    File('${data.path}/databases/indexeddb/v1/x/db.sqlite3')
        .writeAsBytesSync(List.filled(3000, 1));
    File('${data.path}/hsts-storage.sqlite')
        .writeAsBytesSync(List.filled(500, 1));
    // WebKit 磁盘缓存
    Directory('${cache.path}/WebKitCache/Version 17').createSync(recursive: true);
    File('${cache.path}/WebKitCache/Version 17/blob')
        .writeAsBytesSync(List.filled(7000, 1));

    final bytes = await WebCache.diskUsageIn(
      dataDir: data.path,
      cacheDir: cache.path,
    );

    // 1000 + 3000 + 500 + 7000，rss_reader.db / tray_icon.png / feed_icons 不算
    expect(bytes, 11500);
  });

  test('非 Linux 平台不显示也不清理；clear 失败返回 false', () async {
    WebCache.debugIsLinux = false;
    expect(WebCache.supported, isFalse);
    expect(await WebCache.diskUsage(), 0);
    expect(await WebCache.clear(), isFalse);

    var called = false;
    WebCache.debugIsLinux = true;
    WebCache.debugClear = () async => called = true;
    expect(await WebCache.clear(), isTrue);
    expect(called, isTrue);
  });

  test('Linux 上默认调用 webkit_webview 的 clearAll', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('webkit_webview');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    WebCache.debugIsLinux = true;
    expect(await WebCache.clear(), isTrue);
    expect(calls.map((c) => c.method), ['clearAll']);
  });

  testWidgets('存储页显示网页缓存占用，点按钮能清空', (tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var webBytes = 5 * 1024 * 1024;
    var cleared = false;
    WebCache.debugIsLinux = true;
    WebCache.debugUsage = () async => webBytes;
    WebCache.debugClear = () async {
      cleared = true;
      webBytes = 0;
    };

    final db = Db.forTesting(sqlite3.openInMemory());
    addTearDown(db.close);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: const MaterialApp(home: SettingsPage()),
    ));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('存储'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('存储'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('清空网页缓存'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('网页缓存'), findsOneWidget);
    expect(find.text('5.0 MB'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('clear-web-cache')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('clear-web-cache')));
    await tester.pumpAndSettle();

    expect(cleared, isTrue);
    expect(find.text('0 B'), findsWidgets);
    expect(find.text('5.0 MB'), findsNothing);
  });
}
