import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/rsshub_route_picker.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('路由库很大时全部可搜，列表虚拟滚动', (tester) async {
    tester.view.physicalSize = const Size(700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = Db.forTesting(sqlite3.openInMemory());
    final rules = <String, dynamic>{
      for (var i = 0; i < 150; i++)
        'site$i.example': {
          '_name': '站点$i',
          'www': [
            {
              'title': '全部',
              'source': ['/'],
              'target': '/site/$i',
            },
          ],
        },
    };
    db.setCached('rsshubRadarRules', jsonEncode(rules));
    db.setSetting(
      'rsshubRadarFetchedAt',
      '${DateTime.now().millisecondsSinceEpoch}',
    );
    db.setSetting('rsshubRadarCount', '150');

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showRssHubRoutePicker(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('共 150 条路由，输入站点名或关键词搜索'), findsOneWidget);
    expect(find.text('站点0 · 全部'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '站点');
    await tester.pumpAndSettle();
    expect(find.text('匹配 150 条'), findsOneWidget);

    // 虚拟滚动：屏幕外的条目一开始没有构建
    final target = find.text('站点149 · 全部');
    expect(target, findsNothing);
    final list = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(target, 500, scrollable: list.first);
    await tester.pumpAndSettle();
    expect(target, findsOneWidget);
    db.close();
  });
}
