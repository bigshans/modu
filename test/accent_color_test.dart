import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/lan_payload.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('色号解析：带不带 # 都认，非法输入返回 null', () {
    expect(parseAccentColor('#3B5BDB'), const Color(0xFF3B5BDB));
    expect(parseAccentColor('3b5bdb'), const Color(0xFF3B5BDB));
    expect(parseAccentColor('#abc'), const Color(0xFFAABBCC));
    expect(parseAccentColor(''), isNull);
    expect(parseAccentColor('xyz'), isNull);
    expect(parseAccentColor('12345'), isNull);
  });

  test('主题色在浅色/深色下都保证对比度，太浅/太深的色号会被自动调整', () {
    const seeds = [
      Color(0xFF00FF00), // 纯亮绿，浅色下必须压暗
      Color(0xFF3B5BDB),
      Color(0xFF000000), // 纯黑，深色下必须提亮
      Color(0xFFFFFFFF),
    ];
    for (final seed in seeds) {
      final light = AppPalette.light.withAccent(seed);
      final dark = AppPalette.dark.withAccent(seed);
      expect(
        AppPalette.contrastRatio(light.accent, light.surface),
        greaterThanOrEqualTo(4.5),
        reason: '浅色下 $seed 对比度不够',
      );
      expect(
        AppPalette.contrastRatio(dark.accent, dark.surface),
        greaterThanOrEqualTo(4.5),
        reason: '深色下 $seed 对比度不够',
      );
    }
  });

  test('没选主题色时用内置黑白那套，选了只换强调色、中性灰保持中性', () {
    expect(paletteWithAccent(Brightness.light, null).accent,
        AppPalette.light.accent);
    final custom = paletteWithAccent(Brightness.light, const Color(0xFF3B5BDB));
    expect(custom.accent, isNot(AppPalette.light.accent));
    // 内置黑白调色板是纯中性灰（饱和度 0），不跟着主题色偏色
    expect(custom.bg, AppPalette.light.bg);
    expect(custom.surfaceAlt, AppPalette.light.surfaceAlt);
    expect(custom.border, AppPalette.light.border);
    expect(custom.text, AppPalette.light.text);
    // 强调色会被压暗/提亮到对比度够 AA，文字对比度不降
    expect(
      AppPalette.contrastRatio(custom.accent, custom.surface),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      AppPalette.contrastRatio(custom.muted, custom.bg),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      AppPalette.contrastRatio(custom.text, custom.bg),
      greaterThanOrEqualTo(4.5),
    );
    // 纯白的卡片保持纯白，不会反光
    expect(custom.surface, AppPalette.light.surface);
  });

  testWidgets('主题色弹窗：选色只改草稿，点完成才写库', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: MaterialApp(
        theme: buildTheme(AppPalette.light),
        home: const SettingsPage(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('主题色'), findsOneWidget);
    expect(find.text('默认'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('accent-color-entry')));
    await tester.pumpAndSettle();

    // 点「靛蓝」预设：只改草稿，外面不变
    await tester.tap(find.text('靛蓝'));
    await tester.pumpAndSettle();
    expect(db.setting('accentColor'), isNull);

    // 点「完成」才写库
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(db.setting('accentColor'), '#3F5F7A');

    // 再进去点「墨黑」= 回到默认，完成前不变
    await tester.tap(find.byKey(const ValueKey('accent-color-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('墨黑'));
    await tester.pumpAndSettle();
    expect(db.setting('accentColor'), '#3F5F7A');
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(db.setting('accentColor'), '');

    // 手填色号 + 应用：只更新草稿预览，完成才保存
    await tester.tap(find.byKey(const ValueKey('accent-color-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('靛蓝'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('accent-hex-field')),
      '#2b7a4b',
    );
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(db.setting('accentColor'), '');
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(db.setting('accentColor'), '#2B7A4B');

    // 恢复默认也只改草稿，完成才清掉
    await tester.tap(find.byKey(const ValueKey('accent-color-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复默认'));
    await tester.pumpAndSettle();
    expect(db.setting('accentColor'), '#2B7A4B');
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(db.setting('accentColor'), '');

    // 选了不点完成、直接返回：丢弃草稿
    await tester.tap(find.byKey(const ValueKey('accent-color-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('松绿'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(db.setting('accentColor'), '');
    db.close();
  });

  test('局域网同步认主题色这个键', () {
    expect(isLanSyncSettingKey('accentColor'), isTrue);
  });
}
