import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/legacy.dart';

import 'services/desktop.dart';
import 'services/media_guard.dart';
import 'services/notifications.dart';
import 'services/tray_host.dart';
import 'ui/forui_theme.dart';
import 'ui/motion.dart';
import 'ui/notice.dart';
import 'state/providers.dart';
import 'theme.dart';
import 'ui/home_page.dart';

/// 界面整体缩放（uiScale ≠ 1）时，子树的逻辑尺寸放大为
/// `窗口尺寸 / uiScale`，再用 FittedBox 等比缩回窗口大小。
///
/// 系统栏、输入法的高度也要按同样的比例放大（除以 uiScale），否则
/// Scaffold 按未缩放的键盘高度让位，Android 上底部输入框会被输入法挡住一截。
MediaQueryData scaleMediaQueryForUiScale(MediaQueryData mq, double uiScale) {
  if (uiScale == 1.0) return mq;
  final s = uiScale <= 0 ? 1.0 : uiScale;
  return mq.copyWith(
    size: Size(mq.size.width / s, mq.size.height / s),
    padding: mq.padding / s,
    viewPadding: mq.viewPadding / s,
    viewInsets: mq.viewInsets / s,
    systemGestureInsets: mq.systemGestureInsets / s,
  );
}

class RssApp extends ConsumerStatefulWidget {
  const RssApp({super.key, this.startMinimized = false});

  /// 开机自启动时（`--minimized`）：窗口不显示，直接待在托盘里
  final bool startMinimized;

  @override
  ConsumerState<RssApp> createState() => _RssAppState();
}

class _RssAppState extends ConsumerState<RssApp> with WindowListener, WidgetsBindingObserver {
  bool _trayReady = false;
  bool _quitting = false;

  /// 托盘：直接拿 nativeapi 的 TrayIcon，才能区分单击 / 双击 / 右键
  TrayIcon? _tray;
  Menu? _trayMenu;
  final _trayItems = <int, String>{}; // 菜单项 id → 动作
  final _trayMenuItems = <MenuItem>[]; // 持有引用，别被 GC 掉
  ListenerId? _trayIconListener;
  ListenerId? _trayMenuListener;

  /// 同一个动作短时间只认一次：Linux 事件发在菜单项上，Windows 发在菜单上，
  /// 两边都挂监听时可能会重复触发
  String? _lastTrayAction;
  DateTime _lastTrayActionAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (isDesktop) {
      // 托盘/窗口初始化要在首帧之后，避免和 runApp 抢 GTK 主循环
      WidgetsBinding.instance.addPostFrameCallback((_) => _initDesktop());
    }
    // 通知在哪个平台都要先初始化；点通知把窗口叫回来
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await Notifications.init(onOpen: () {
        if (isDesktop) _showWindow();
        // 桌面和手机都一样：点通知跳到最新那篇文章
        ref.read(openLatestRequestProvider.notifier).request();
      });
      // Android 13+ 通知权限默认是关的：设置里「订阅更新时通知」默认开着，
      // 不问一次用户就永远收不到，看起来像后台更新没生效
      if (Platform.isAndroid &&
          (ref.read(dbProvider).setting('notifyUpdates') ?? '1') == '1') {
        await Notifications.requestPermission();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (isDesktop) {
      windowManager.removeListener(this);
      _disposeTray();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 手机切后台 / 锁屏也把内嵌网页里的声音停掉
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(MediaGuard.pauseAll());
    } else if (state == AppLifecycleState.resumed) {
      unawaited(MediaGuard.resumeAll());
    }
  }

  // ------------------------------------------------------------- 桌面集成

  Future<void> _initDesktop() async {
    await windowManager.ensureInitialized();
    const options = WindowOptions(
      size: Size(1360, 860),
      minimumSize: Size(880, 600),
      center: true,
      title: '墨读RSS',
      titleBarStyle: TitleBarStyle.normal,
    );
    // 开机自启动带了 --minimized：托盘宿主在才藏着，否则窗口藏了就找不回来了
    final hideToTray = widget.startMinimized && await trayHostAvailable();
    await windowManager.waitUntilReadyToShow(options, () async {
      if (hideToTray) return;
      await windowManager.show();
      await windowManager.focus();
    });
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
    await _initTray();
    // 带了 --minimized 但托盘没建起来：别把窗口藏死，照常显示
    if (hideToTray && !_trayReady) {
      await windowManager.show();
      await windowManager.focus();
    }
  }

  Future<void> _initTray() async {
    try {
      final tray = TrayIcon.create();
      if (tray == null) return;
      _tray = tray;

      final icon = ImageAsset.fromAsset('assets/icon/tray_icon.png');
      if (icon != null) tray.icon = icon;
      // tooltip 在 Linux / Windows 都支持；setTitle 只有 macOS 有意义
      tray.setTooltip('墨读RSS');
      tray.setVisible(true);

      final menu = Menu.create();
      if (menu != null) {
        _trayMenu = menu;
        void addItem(String action, String label) {
          final item = MenuItem.createWithLabelAndType(label, MenuItemType.normal);
          if (item == null) return;
          menu.addItem(item);
          _trayMenuItems.add(item);
          _trayItems[item.id] = action;
          // Linux 的点击事件是发在菜单项自己身上的
          item.addListener((event) {
            if (event is MenuItemClickedEvent) _onTrayAction(action);
          });
        }

        addItem('show', '打开墨读RSS');
        addItem('refresh', '刷新全部订阅');
        menu.addSeparator();
        addItem('quit', '退出');

        tray.setContextMenu(menu);
        // 菜单只挂在右键上：左键留着恢复窗口用
        tray.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
        // Windows 上事件发在菜单上，这里也挂一份
        _trayMenuListener = menu.addListener((event) {
          if (event is MenuItemClickedEvent) _onTrayAction(_trayItems[event.itemId]);
        });
      }

      _trayIconListener = tray.addListener((event) {
        switch (event) {
          // KDE 上单击直接来 Clicked，GNOME 上单击是弹菜单、双击才来
          case TrayIconClickedEvent() || TrayIconDoubleClickedEvent():
            _showWindow();
          case TrayIconRightClickedEvent():
            tray.openContextMenu();
        }
      });

      _trayReady = true;
    } catch (e) {
      // 环境里没有托盘（比如纯 Wayland 无 StatusNotifier），不影响正常使用
      debugPrint('[tray] 初始化失败：$e');
      _trayReady = false;
    }
  }

  void _onTrayAction(String? action) {
    if (action == null) return;
    final now = DateTime.now();
    if (action == _lastTrayAction &&
        now.difference(_lastTrayActionAt) < const Duration(milliseconds: 300)) {
      return;
    }
    _lastTrayAction = action;
    _lastTrayActionAt = now;

    switch (action) {
      case 'show':
        _showWindow();
      case 'refresh':
        ref.read(syncProvider.notifier).refreshAll();
      case 'quit':
        _quit();
    }
  }

  void _disposeTray() {
    final tray = _tray;
    if (tray == null) return;
    if (_trayIconListener != null) tray.removeListener(_trayIconListener!);
    if (_trayMenuListener != null) _trayMenu?.removeListener(_trayMenuListener!);
    _trayMenuItems.clear();
    _trayIconListener = null;
    _trayMenuListener = null;
    try {
      tray.setVisible(false);
      tray.setContextMenu(null);
      tray.dispose();
      _trayMenu?.dispose();
    } catch (_) {}
    _tray = null;
    _trayMenu = null;
  }

  /// 从托盘把窗口叫回来：最小化、隐藏、失焦三种都要能恢复。
  ///
  /// 每一步都单独兜底——某个平台少了某个方法，不能把「显示窗口」整个带崩。
  Future<void> _showWindow() async {
    Future<void> step(String name, Future<void> Function() run) async {
      try {
        await run();
      } catch (e) {
        debugPrint('[window] $name 失败：$e');
      }
    }

    // 先 show：能处理「收进托盘被 hide」以及大多数最小化情况
    await step('show', windowManager.show);
    await step('restore', windowManager.restore);
    await step('focus', windowManager.focus);
    unawaited(MediaGuard.resumeAll());

    // Wayland 下 gtk_window_present 对已经最小化的窗口经常无效，
    // 而 isMinimized 又查不出真实状态（合成器自己最小化时 GDK 不知道）。
    // 所以只要「还最小化」或者「没拿到焦点」，就重新 map 一次：hide → show。
    final minimized = await _safeIsMinimized() ?? false;
    final focused = await _safeIsFocused();
    if (minimized || !focused) {
      await step('hide', windowManager.hide);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await step('show#2', windowManager.show);
      await step('restore#2', windowManager.restore);
      await step('focus#2', windowManager.focus);
    }
  }

  Future<bool> _safeIsFocused() async {
    try {
      return await windowManager.isFocused();
    } catch (e) {
      debugPrint('[window] isFocused 查询失败：$e');
      return true; // 查不出来就当有焦点，别乱折腾窗口
    }
  }

  Future<bool?> _safeIsMinimized() async {
    try {
      return await windowManager.isMinimized();
    } catch (e) {
      debugPrint('[window] isMinimized 查询失败：$e');
      return null;
    }
  }

  Future<void> _quit() async {
    _quitting = true;
    try {
      await MediaGuard.pauseAll();
    } catch (_) {}
    // 先关窗口：托盘菜单项的回调还在栈上，先把托盘拆了容易卡住
    try {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (e) {
      debugPrint('[window] 退出失败：$e');
      exit(0);
    }
    _disposeTray();
    // 兜底：个别窗口管理器 destroy 之后进程还赖着不退出
    await Future<void>.delayed(const Duration(milliseconds: 400));
    exit(0);
  }

  // ------------------------------------------------------------- 回调

  @override
  void onWindowClose() async {
    if (_quitting) return;
    // 点关闭不退出，收进托盘继续在后台刷新
    if (ref.read(closeToTrayProvider) && _trayReady) {
      unawaited(MediaGuard.pauseAll());
      await windowManager.hide();
    } else {
      await _quit();
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(themeModeProvider);
    final accent = ref.watch(accentColorProvider);
    final lightPalette = paletteWithAccent(Brightness.light, accent);
    final darkPalette = paletteWithAccent(Brightness.dark, accent);

    final uiScale = ref.watch(uiScaleProvider);

    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      title: '墨读RSS',
      debugShowCheckedModeBanner: false,
      // Material 自带的控件（日期选择器等）默认只有英文文案，
      // 接上 material_ui 自带的多语言资源，中文界面里弹出的日期选择器才是中文。
      localizationsDelegates: [
        ...GlobalMaterialLocalizations.delegates,
        FLocalizations.delegate,
      ],
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      themeMode: mode,
      theme: buildTheme(lightPalette),
      darkTheme: buildTheme(darkPalette),
      themeAnimationDuration: Motion.normal,
      themeAnimationCurve: Motion.curve,
      home: const HomePage(),
      builder: (context, child) {
        final dark = Theme.of(context).brightness == Brightness.dark;
        final palette = dark ? darkPalette : lightPalette;
        Widget content = AppColors(
          palette: palette,
          child: FTheme(
            data: buildForuiTheme(palette),
            motion: const FThemeMotion(curve: Motion.curve),
            child: child ?? const SizedBox.shrink(),
          ),
        );
        if (uiScale == 1.0) return content;
        // 整体缩放：先让 MediaQuery 以为屏幕变小（内容按更小的逻辑尺寸排版），
        // 再用 FittedBox 等比拉回整个窗口大小。FittedBox 会正确换算命中测试，
        // 所以缩放后点击位置仍然准确。
        // 系统栏和键盘的高度跟着一起缩放，否则键盘弹起时底部会被挡住一截。
        final mq = MediaQuery.of(context);
        final scaled = scaleMediaQueryForUiScale(mq, uiScale);
        return MediaQuery(
          data: scaled,
          child: FittedBox(
            fit: BoxFit.contain,
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: scaled.size.width,
              height: scaled.size.height,
              child: content,
            ),
          ),
        );
      },
    );
  }
}
