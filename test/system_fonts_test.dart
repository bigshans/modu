import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/system_fonts.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('fc-list 输出能解析成家族名', () {
    final fonts = SystemFonts.parseFcList(
      'Noto Sans CJK SC,Noto Sans CJK SC Thin\n'
      'Noto Serif CJK SC\n'
      '\n'
      'Noto Sans CJK SC\n',
    );
    expect(fonts, ['Noto Sans CJK SC', 'Noto Sans CJK SC Thin', 'Noto Serif CJK SC']);
  });

  test('选了「系统」并用指定字体时，正文就用它', () {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('readerFont', ReaderFont.system.name);

    final container = ProviderContainer(overrides: [dbProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);

    expect(container.read(readingFontProvider).family, isNull, reason: '没选就是系统默认');

    container.read(readerFontFamilyProvider.notifier).set('Noto Sans CJK SC');
    expect(container.read(readingFontProvider).family, 'Noto Sans CJK SC');
    expect(db.setting('readerFontFamily'), 'Noto Sans CJK SC');

    // 清空 = 回到系统默认
    container.read(readerFontFamilyProvider.notifier).set('');
    expect(container.read(readingFontProvider).family, isNull);
  });

  test('Windows 上「系统」默认用微软雅黑 UI，不回退宋体', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;

    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('readerFont', ReaderFont.system.name);
    final container = ProviderContainer(overrides: [dbProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);

    final spec = container.read(readingFontProvider);
    expect(spec.family, kWindowsUiFontFamily);
    expect(spec.fallback, contains('Microsoft YaHei'));
    db.close();
  });

  test('没选系统字体时不受它影响', () {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('readerFont', ReaderFont.serif.name);
    db.setSetting('readerFontFamily', 'Foo Sans');

    final container = ProviderContainer(overrides: [dbProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);

    expect(container.read(readingFontProvider).family, ReaderFont.serif.family);
  });
}
