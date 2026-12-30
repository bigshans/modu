import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/app_menu.dart';
import 'package:modu/ui/forui_theme.dart';
import 'package:modu/ui/notice.dart';

/// 和 app.dart 一样包上 Forui 主题与本地化，走真实的浮层样式
Widget _wrap(Widget home, {bool withRootNavigator = true}) {
  final palette = paletteWithAccent(Brightness.light, null);
  return FTheme(
    data: buildForuiTheme(palette),
    child: MaterialApp(
      navigatorKey: withRootNavigator ? rootNavigatorKey : null,
      localizationsDelegates: [
        ...GlobalMaterialLocalizations.delegates,
        FLocalizations.delegate,
      ],
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      home: home,
    ),
  );
}

/// 一个简单的页面，返回它的 context 方便直接调浮层 API
Widget _page(void Function(BuildContext) onContext) => Builder(
  builder: (context) {
    onContext(context);
    return const Scaffold(body: Center(child: Text('页面内容')));
  },
);

void main() {
  tearDown(clearToasts);

  testWidgets('浮层提示在顶部居中，不是底部 SnackBar', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showNotice(context, '链接已复制'),
                  child: const Text('触发'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('触发'));
      await tester.pump();

      expect(find.text('链接已复制'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing, reason: '不该用底部 SnackBar');
      // 顶部提示：落点在上半屏，别挡着正文下面几行
      final box = tester.getRect(find.text('链接已复制'));
      expect(box.top, lessThan(120));

      // 到点自己消失
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('链接已复制'), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('同时只留一条提示', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    showNotice(context, '第一条');
                    showNotice(context, '第二条');
                  },
                  child: const Text('触发'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('触发'));
      await tester.pump();

      expect(find.text('第一条'), findsNothing);
      expect(find.text('第二条'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('移动端也是顶部浮层', (tester) async {
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showNotice(context, '已复制'),
                child: const Text('触发'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('触发'));
    await tester.pump();

    expect(find.text('已复制'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('rootNavigatorKey 没挂时从 context 的 root overlay 兜底', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showNotice(context, '已复制'),
                child: const Text('触发'),
              ),
            ),
          ),
        ),
        withRootNavigator: false,
      ),
    );

    await tester.tap(find.text('触发'));
    await tester.pump();

    expect(find.text('已复制'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('context 也没有 overlay 时才退回 SnackBar', (tester) async {
    final palette = paletteWithAccent(Brightness.light, null);
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      FTheme(
        data: buildForuiTheme(palette),
        child: Localizations(
          locale: const Locale('zh', 'CN'),
          delegates: [
            ...GlobalMaterialLocalizations.delegates,
            FLocalizations.delegate,
          ],
          child: MediaQuery(
            data: const MediaQueryData(size: Size(800, 600)),
            child: ScaffoldMessenger(
              key: messengerKey,
              child: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: TextButton(
                      onPressed: () => showNotice(context, '已复制'),
                      child: const Text('触发'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('触发'));
    await tester.pump();

    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('右键菜单按系统返回键关闭，页面保留', (tester) async {
    var tapped = false;
    late BuildContext ctx;
    await tester.pumpWidget(_wrap(_page((c) => ctx = c)));

    unawaited(
      showContextMenu(ctx, const Offset(120, 120), [
        MenuEntry(label: '复制链接', onTap: () => tapped = true),
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('复制链接'), findsOneWidget);

    final handled = await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(handled, isTrue);
    expect(find.text('复制链接'), findsNothing);
    expect(find.text('页面内容'), findsOneWidget);
    expect(tapped, isFalse);
  });

  testWidgets('右键菜单按 Escape 关闭并恢复焦点', (tester) async {
    final listFocus = FocusNode(debugLabel: 'list');
    addTearDown(listFocus.dispose);
    late BuildContext ctx;
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) {
            ctx = context;
            return Scaffold(
              body: Focus(
                focusNode: listFocus,
                child: const Center(child: Text('页面内容')),
              ),
            );
          },
        ),
      ),
    );
    listFocus.requestFocus();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, same(listFocus));

    unawaited(
      showContextMenu(ctx, const Offset(120, 120), [
        MenuEntry(label: '收藏', onTap: () {}),
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('收藏'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, isNot(same(listFocus)));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.text('收藏'), findsNothing);
    expect(FocusManager.instance.primaryFocus, same(listFocus));
  });

  testWidgets('菜单项点击后立即执行回调，不等退出动画', (tester) async {
    var tapped = false;
    late BuildContext ctx;
    await tester.pumpWidget(_wrap(_page((c) => ctx = c)));

    unawaited(
      showContextMenu(ctx, const Offset(120, 120), [
        MenuEntry(label: '收藏', onTap: () => tapped = true),
      ]),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('收藏'));
    await tester.pump();
    expect(tapped, isTrue, reason: 'pop 时 future 就完成，回调不该等退出动画');

    await tester.pumpAndSettle();
    expect(find.text('收藏'), findsNothing);
  });

  testWidgets('底部面板按系统返回键关闭，页面保留', (tester) async {
    var tapped = false;
    late BuildContext ctx;
    await tester.pumpWidget(_wrap(_page((c) => ctx = c)));

    unawaited(
      showActionSheet(ctx, [
        MenuEntry(label: '标为已读', onTap: () => tapped = true),
      ], title: '标题'),
    );
    await tester.pumpAndSettle();
    expect(find.text('标题'), findsOneWidget);
    expect(find.text('标为已读'), findsOneWidget);

    final handled = await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(handled, isTrue);
    expect(find.text('标为已读'), findsNothing);
    expect(find.text('页面内容'), findsOneWidget);
    expect(tapped, isFalse);
  });

  testWidgets('底部面板选中条目后立即回调并恢复焦点', (tester) async {
    var tapped = false;
    final listFocus = FocusNode(debugLabel: 'list');
    addTearDown(listFocus.dispose);
    late BuildContext ctx;
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) {
            ctx = context;
            return Scaffold(
              body: Focus(
                focusNode: listFocus,
                child: const Center(child: Text('页面内容')),
              ),
            );
          },
        ),
      ),
    );
    listFocus.requestFocus();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, same(listFocus));

    unawaited(
      showActionSheet(ctx, [
        MenuEntry(label: '标为已读', onTap: () => tapped = true),
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('标为已读'), findsOneWidget);

    await tester.tap(find.text('标为已读'));
    await tester.pump();
    expect(tapped, isTrue, reason: 'pop 时 future 就完成，回调不该等退出动画');

    await tester.pumpAndSettle();
    expect(find.text('标为已读'), findsNothing);
    expect(FocusManager.instance.primaryFocus, same(listFocus));
  });
}
