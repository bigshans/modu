import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('设置页分段控件默认就有选中 pill，切换后仍保留', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();

    // 外观「主题模式」和阅读排版「正文字体」两个分段控件
    Finder segmentedStacks() => find.byWidgetPredicate(
      (w) => w is Stack && w.clipBehavior == Clip.none,
    );
    expect(segmentedStacks(), findsNWidgets(2));
    for (final e in segmentedStacks().evaluate()) {
      expect(
        find.descendant(
          of: find.byWidget(e.widget),
          matching: find.byType(Positioned),
        ),
        findsOneWidget,
      );
    }

    // 切换主题模式到「深色」，动画结束后 pill 仍在
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    for (final e in segmentedStacks().evaluate()) {
      expect(
        find.descendant(
          of: find.byWidget(e.widget),
          matching: find.byType(Positioned),
        ),
        findsOneWidget,
      );
    }
  });
}
