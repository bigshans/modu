import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/theme.dart';

void main() {
  test('正文字体里有「无衬线」和「系统」', () {
    expect(ReaderFont.sans.label, '无衬线');
    expect(ReaderFont.sans.family, isNotNull, reason: '无衬线要指定具体字族');
    expect(ReaderFont.sans.fallback, isNotEmpty);
    expect(ReaderFont.system.label, '系统');
    expect(ReaderFont.system.family, isNull, reason: '系统字体 = 不指定字族');
  });

  test('字体选择能按名字存取，未知值回落衬线', () {
    expect(ReaderFont.fromName('system'), ReaderFont.system);
    expect(ReaderFont.fromName('sans'), ReaderFont.sans);
    expect(ReaderFont.fromName('nope'), ReaderFont.serif);
    expect(ReaderFont.fromName(null), ReaderFont.serif);
  });

  test('衬线正文用内置 Noto Serif SC，缺字时还有系统字体兜底', () {
    expect(ReaderFont.serif.family, kModuSerifFamily);
    expect(ReaderFont.serif.fallback, contains('Noto Serif CJK SC'));
    expect(ReaderFont.serif.fallback, contains('SimSun'));
    expect(kSerifFallback, contains(kModuSerifFamily));
  });

  test('Windows 界面默认字体换成微软雅黑 UI，其他平台不覆盖', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final win = buildTheme(AppPalette.light);
    expect(win.textTheme.bodyMedium?.fontFamily, kWindowsUiFontFamily);
    expect(
      win.textTheme.bodyMedium?.fontFamilyFallback,
      contains('Microsoft YaHei'),
    );
    expect(win.textTheme.titleLarge?.fontFamily, kWindowsUiFontFamily);

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final linux = buildTheme(AppPalette.light);
    expect(linux.textTheme.bodyMedium?.fontFamily, isNot(kWindowsUiFontFamily));
  });
}
