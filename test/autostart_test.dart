import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/autostart.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('modu-autostart-');
    // 这一组按 Linux 的 XDG 自启动项来测，跨平台跑测试时也固定住
    AutoStart.debugIsLinux = true;
    AutoStart.debugIsWindows = false;
    AutoStart.debugEnv = {'XDG_CONFIG_HOME': tmp.path, 'HOME': tmp.path};
    AutoStart.debugExecutable = '/opt/modu/modu';
  });

  tearDown(() {
    AutoStart.debugEnv = null;
    AutoStart.debugExecutable = null;
    AutoStart.debugIsLinux = null;
    AutoStart.debugIsWindows = null;
    AutoStart.debugRun = null;
    AutoStart.debugRunSync = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('自启动文件路径跟着 XDG_CONFIG_HOME 走，没有就用 ~/.config', () {
    expect(
      AutoStart.autostartPath(
        env: {'XDG_CONFIG_HOME': '/x/cfg', 'HOME': '/home/u'},
      ),
      '/x/cfg/autostart/com.aerian.rss_reader.desktop',
    );
    expect(
      AutoStart.autostartPath(env: {'HOME': '/home/u'}),
      '/home/u/.config/autostart/com.aerian.rss_reader.desktop',
    );
    expect(AutoStart.autostartPath(env: const {}), isNull);
  });

  test('.desktop 里的 Exec：最小化才带 --minimized，路径有空格会加引号', () {
    final plain = AutoStart.desktopEntry(
      executable: '/opt/modu/modu',
      minimized: false,
    );
    expect(plain, contains('Exec=/opt/modu/modu\n'));
    expect(plain, isNot(contains('--minimized')));

    final minimized = AutoStart.desktopEntry(
      executable: '/opt/modu/modu',
      minimized: true,
    );
    expect(minimized, contains('Exec=/opt/modu/modu --minimized\n'));

    final spaced = AutoStart.desktopEntry(
      executable: '/home/a b/modu',
      minimized: true,
    );
    expect(spaced, contains('Exec="/home/a b/modu" --minimized\n'));
  });

  test('apply 写文件、删文件；startMinimized 变化会同步改写 Exec', () async {
    final path = AutoStart.autostartPath()!;
    final file = File(path);
    expect(AutoStart.isEnabled, isFalse);

    expect(await AutoStart.apply(enabled: true, minimized: false), isNull);
    expect(AutoStart.isEnabled, isTrue);
    expect(file.readAsStringSync(), contains('Exec=/opt/modu/modu\n'));

    expect(await AutoStart.apply(enabled: true, minimized: true), isNull);
    expect(file.readAsStringSync(), contains('--minimized'));

    expect(await AutoStart.apply(enabled: false, minimized: true), isNull);
    expect(AutoStart.isEnabled, isFalse);
    expect(file.existsSync(), isFalse);
  });

  testWidgets('设置页两个开关：打开自启动写文件，再开最小化改写 Exec', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: const MaterialApp(home: SettingsPage()),
    ));
    await tester.pumpAndSettle();

    // 文件读写是同步 IO，点完等微任务和重绘就行
    Future<void> settleIo() async {
      await tester.pumpAndSettle();
    }

    expect(find.text('开机自动启动'), findsOneWidget);
    expect(find.text('启动时最小化到托盘'), findsOneWidget);
    expect(AutoStart.isEnabled, isFalse);

    await tester.tap(find.text('开机自动启动'));
    await settleIo();
    expect(AutoStart.isEnabled, isTrue);
    expect(File(AutoStart.autostartPath()!).readAsStringSync(),
        isNot(contains('--minimized')));

    await tester.tap(find.text('启动时最小化到托盘'));
    await settleIo();
    expect(db.setting('startMinimized'), '1');
    expect(File(AutoStart.autostartPath()!).readAsStringSync(),
        contains('--minimized'));

    // 关掉最小化再关自启动
    await tester.tap(find.text('启动时最小化到托盘'));
    await settleIo();
    expect(db.setting('startMinimized'), '0');
    expect(File(AutoStart.autostartPath()!).readAsStringSync(),
        isNot(contains('--minimized')));

    await tester.tap(find.text('开机自动启动'));
    await settleIo();
    expect(AutoStart.isEnabled, isFalse);
    db.close();
  });

  test('Windows Run 值命令行：路径加引号，最小化带 --minimized', () {
    const exe = r'C:\Users\aerian\AppData\Local\Programs\Modu\modu.exe';
    expect(
      AutoStart.windowsCommandLine(executable: exe, minimized: false),
      '"$exe"',
    );
    expect(
      AutoStart.windowsCommandLine(executable: exe, minimized: true),
      '"$exe" --minimized',
    );
    // 本来就带引号的不重复加
    expect(
      AutoStart.windowsCommandLine(
        executable: '"$exe"',
        minimized: true,
      ),
      '"$exe" --minimized',
    );
  });

  test('Windows 自启动：apply 写 / 删注册表 Run 值，isEnabled 查得到', () async {
    String? registryValue;
    final calls = <List<String>>[];
    AutoStart.debugIsLinux = false;
    AutoStart.debugIsWindows = true;
    AutoStart.debugExecutable = r'C:\Users\aerian\AppData\Local\Modu\modu.exe';

    AutoStart.debugRun = (exe, args) async {
      calls.add([exe, ...args]);
      if (args.first == 'add') {
        registryValue = args[args.indexOf('/d') + 1];
        return ProcessResult(1, 0, '', '');
      }
      if (args.first == 'delete') {
        registryValue = null;
        return ProcessResult(1, 0, '', '');
      }
      return ProcessResult(1, 1, '', 'not found');
    };
    AutoStart.debugRunSync = (exe, args) {
      if (args.first == 'query' && registryValue != null) {
        return ProcessResult(
          1,
          0,
          '\r\nHKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Run\r\n'
              '    ${AutoStart.windowsRunValue}    REG_SZ    $registryValue\r\n',
          '',
        );
      }
      return ProcessResult(1, 1, '', 'not found');
    };

    expect(AutoStart.supported, isTrue);
    expect(AutoStart.isEnabled, isFalse);

    expect(await AutoStart.apply(enabled: true, minimized: false), isNull);
    expect(AutoStart.isEnabled, isTrue);
    expect(registryValue,
        '"C:\\Users\\aerian\\AppData\\Local\\Modu\\modu.exe"');
    expect(
      calls.last,
      [
        'reg',
        'add',
        AutoStart.windowsRunKey,
        '/v',
        AutoStart.windowsRunValue,
        '/t',
        'REG_SZ',
        '/d',
        registryValue,
        '/f',
      ],
    );

    expect(await AutoStart.apply(enabled: true, minimized: true), isNull);
    expect(registryValue, endsWith(' --minimized'));

    expect(await AutoStart.apply(enabled: false, minimized: true), isNull);
    expect(registryValue, isNull);
    expect(AutoStart.isEnabled, isFalse);
  });

  test('Windows 自启动：reg 失败时返回错误说明', () async {
    AutoStart.debugIsLinux = false;
    AutoStart.debugIsWindows = true;
    AutoStart.debugExecutable = r'C:\Modu\modu.exe';
    AutoStart.debugRun =
        (exe, args) async => ProcessResult(1, 1, '', '拒绝访问。');
    AutoStart.debugRunSync =
        (exe, args) => ProcessResult(1, 1, '', 'not found');

    final err = await AutoStart.apply(enabled: true, minimized: false);
    expect(err, contains('写入自启动项失败'));
    expect(err, contains('拒绝访问'));
    // 关掉一个本来就不存在的自启动项不算失败
    expect(await AutoStart.apply(enabled: false, minimized: false), isNull);
  });
}
