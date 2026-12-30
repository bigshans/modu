import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:modu/data/db.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:modu/ui/add_feed_dialog.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('小屏上添加订阅弹窗不溢出，也没有 OPML 入口', (tester) async {
    // 320×640 这种窄屏 + 字体放大：底部按钮最容易挤爆
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: FTheme(
          data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
          child: MaterialApp(
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              FLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
              child: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => TextButton(
                    onPressed: () => showAddFeedDialog(context, ref),
                    child: const Text('打开'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('从 OPML 导入'), findsNothing);
    expect(find.text('查找订阅源'), findsOneWidget);
    expect(find.text('添加'), findsOneWidget);
    expect(find.text('AI 建议'), findsOneWidget);

    await tester.tap(find.text('AI 建议'));
    await tester.pump();
    expect(find.textContaining('先填订阅地址'), findsOneWidget);

    // 弹窗里可以手动新建文件夹，新建后直接选中
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '新分类');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(db.folderNames(), contains('新分类'));
    final chip = tester.widget<ChoiceChip>(
      find.widgetWithText(ChoiceChip, '新分类'),
    );
    expect(chip.selected, isTrue);
    db.close();
  });

  testWidgets('添加订阅的更多设置和编辑订阅对等，默认收起不晃眼', (tester) async {
    tester.view.physicalSize = const Size(700, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = Db.forTesting(sqlite3.openInMemory());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: FTheme(
          data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
          child: MaterialApp(
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              FLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => showAddFeedDialog(context, ref),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('更多设置'), findsOneWidget);
    expect(find.text('全部跟随全局'), findsOneWidget);
    expect(find.text('更新频率'), findsNothing, reason: '高级设置默认收起');

    await tester.tap(find.text('更多设置'));
    await tester.pumpAndSettle();
    for (final label in ['更新频率', '翻译方式', '目标语言', '正文抓取', '网络代理']) {
      expect(find.text(label), findsOneWidget, reason: '和编辑订阅同一套选项：$label');
    }

    // 改一项，收起后的摘要要能看见，不用展开也知道自己设过什么
    await tester.tap(find.text('跟随全局').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('15 分钟').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('每 15 分钟更新'), findsOneWidget);
    db.close();
  });

  testWidgets('粘 RSSHub 路由时直接显示路由和实例选择，不用翻更多设置', (tester) async {
    tester.view.physicalSize = const Size(700, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = Db.forTesting(sqlite3.openInMemory());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: FTheme(
          data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
          child: MaterialApp(
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              FLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => showAddFeedDialog(context, ref),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField).first,
      'rsshub://twitter/user/xxx',
    );
    await tester.pumpAndSettle();

    expect(find.text('RSSHub 路由'), findsOneWidget);
    expect(find.text('/twitter/user/xxx'), findsOneWidget);
    expect(find.text('实例'), findsOneWidget, reason: '实例选择直接摆在外面');
    expect(find.text('rsshub.app'), findsOneWidget, reason: '只摆当前实例，不把二十个都铺开');
    expect(find.textContaining('rsshub.app/twitter/user/xxx'), findsOneWidget);
    expect(find.text('更新频率'), findsNothing, reason: '普通更多设置仍然收着');

    // 点当前实例才弹出完整列表
    await tester.tap(find.text('rsshub.app'));
    await tester.pumpAndSettle();
    expect(find.text('选择 RSSHub 实例'), findsOneWidget);
    expect(find.text('rsshub.rssforever.com'), findsOneWidget);
    await tester.tap(find.text('rsshub.rssforever.com'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('rsshub.rssforever.com/twitter/user/xxx'),
      findsOneWidget,
    );
    db.close();
  });

  testWidgets('不知道路由时可以搜一条、填参数后塞回添加框', (tester) async {
    tester.view.physicalSize = const Size(700, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = Db.forTesting(sqlite3.openInMemory());
    final cached = {
      'bilibili.com': {
        '_name': '哔哩哔哩',
        'space': [
          {
            'title': 'UP 主动态',
            'source': ['/:uid'],
            'target': '/bilibili/user/dynamic/:uid',
          },
        ],
      },
    };
    db.setCached('rsshubRadarRules', jsonEncode(cached));
    db.setSetting(
      'rsshubRadarFetchedAt',
      '${DateTime.now().millisecondsSinceEpoch}',
    );
    db.setSetting('rsshubRadarCount', '1');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: FTheme(
          data: buildForuiTheme(paletteWithAccent(Brightness.light, null)),
          child: MaterialApp(
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              FLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => showAddFeedDialog(context, ref),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('不知道路由？找一条并填参数'));
    await tester.pumpAndSettle();
    expect(find.text('找 RSSHub 路由'), findsOneWidget);
    expect(find.text('哔哩哔哩 · UP 主动态'), findsOneWidget);

    await tester.tap(find.text('哔哩哔哩 · UP 主动态'));
    await tester.pumpAndSettle();
    expect(find.text('填写路由参数'), findsOneWidget);
    expect(find.text('必填'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, '123456');
    await tester.pumpAndSettle();
    expect(find.text('/bilibili/user/dynamic/123456'), findsOneWidget);

    await tester.tap(find.text('使用这个路由'));
    await tester.pumpAndSettle();
    final input = tester.widget<TextField>(find.byType(TextField).first);
    expect(input.controller?.text, 'rsshub://bilibili/user/dynamic/123456');
    expect(find.text('RSSHub 路由'), findsOneWidget);
    db.close();
  });
}
