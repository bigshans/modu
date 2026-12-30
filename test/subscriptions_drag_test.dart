import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/subscriptions_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Db db;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    db.addFeed(url: 'https://x.com/a', title: 'A 源', folder: '科技');
    db.addFeed(url: 'https://x.com/b', title: 'B 源', folder: '科技');
    db.addFeed(url: 'https://x.com/c', title: 'C 源', folder: '科技');
  });

  tearDown(() => db.close());

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: const MaterialApp(home: SubscriptionsPage()),
    ));
    await tester.pumpAndSettle();
  }

  List<String> order() => [
        for (final f in db.feeds())
          if (f.folder == '科技') f.title,
      ];

  testWidgets('桌面端：拖到另一行上就插到它前面', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await pump(tester);
      expect(order(), ['A 源', 'B 源', 'C 源']);

      final gesture = await tester.startGesture(tester.getCenter(find.text('C 源')));
      await tester.pump(const Duration(milliseconds: 60));
      await gesture.moveTo(tester.getCenter(find.text('A 源')));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(order(), ['C 源', 'A 源', 'B 源']);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('移动端：长按后也能拖', (tester) async {
    await pump(tester);

    final gesture = await tester.startGesture(tester.getCenter(find.text('C 源')));
    await tester.pump(const Duration(milliseconds: 600)); // 触发长按
    await gesture.moveTo(tester.getCenter(find.text('A 源')));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(order(), ['C 源', 'A 源', 'B 源']);
  });
}
