import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:modu/data/db.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:modu/ui/edit_feed_dialog.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('编辑订阅页可以改文件夹，也有 AI 建议按钮', (tester) async {
    tester.view.physicalSize = const Size(700, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = Db.forTesting(sqlite3.openInMemory());
    db.createFolder('科技');
    final id = db.addFeed(url: 'https://a.com/feed', title: 'A');
    final feed = db.feed(id)!;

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
                  onPressed: () => showEditFeedDialog(context, ref, feed),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('文件夹'), findsOneWidget);
    expect(find.text('AI 建议'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '科技'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, '科技'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(db.feed(id)!.folder, '科技');
    db.close();
  });

  testWidgets('编辑订阅同样用收起的更多设置；改过的订阅默认展开', (tester) async {
    tester.view.physicalSize = const Size(700, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = Db.forTesting(sqlite3.openInMemory());
    final id = db.addFeed(url: 'https://b.com/feed', title: 'B');
    final feed = db.feed(id)!;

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
                  onPressed: () => showEditFeedDialog(context, ref, feed),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('更多设置'), findsOneWidget);
    expect(find.text('全部跟随全局'), findsOneWidget);
    expect(find.text('更新频率'), findsNothing, reason: '没改过的订阅不摊开一堆选项');

    await tester.tap(find.text('更多设置'));
    await tester.pumpAndSettle();
    for (final label in ['更新频率', '翻译方式', '目标语言', '正文抓取', '网络代理']) {
      expect(find.text(label), findsOneWidget);
    }
    db.close();
  });

  testWidgets('已经自定义过的订阅，编辑时直接展开并显示摘要', (tester) async {
    tester.view.physicalSize = const Size(700, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = Db.forTesting(sqlite3.openInMemory());
    final id = db.addFeed(
      url: 'https://c.com/feed',
      title: 'C',
      refreshInterval: 60,
      translateMode: 'bilingual',
      fetchPolicy: 'always',
      proxyMode: 'proxy',
    );
    final feed = db.feed(id)!;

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
                  onPressed: () => showEditFeedDialog(context, ref, feed),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('每 1 小时更新 · 双语对照 · 总是抓网页 · 走代理'), findsOneWidget);
    expect(find.text('更新频率'), findsOneWidget, reason: '自定义过的直接展开');
    db.close();
  });

  testWidgets('RSSHub 订阅编辑时直接显示路由和实例，不必展开更多设置', (tester) async {
    tester.view.physicalSize = const Size(700, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = Db.forTesting(sqlite3.openInMemory());
    final id = db.addFeed(
      url: 'https://rsshub.app/twitter/user/xxx',
      title: '推特',
      rsshubBase: 'https://rsshub.app',
    );
    final feed = db.feed(id)!;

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
                  onPressed: () => showEditFeedDialog(context, ref, feed),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('RSSHub 路由'), findsOneWidget);
    expect(find.text('/twitter/user/xxx'), findsOneWidget);
    expect(find.text('实例'), findsOneWidget);
    expect(find.text('更新频率'), findsNothing, reason: 'RSSHub 身份不该把更多设置顶开');
    db.close();
  });
}
