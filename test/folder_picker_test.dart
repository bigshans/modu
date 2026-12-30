import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/ui/folder_picker.dart';

void main() {
  Future<void> pump(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
  }

  testWidgets('AI 一次给两类建议：点「选择」选已有，点「新增」建新分类', (tester) async {
    var selected = 0;
    var created = 0;
    await pump(
      tester,
      FolderPicker(
        folders: const ['科技', '资讯'],
        selected: null,
        onSelected: (_) {},
        onNewFolder: () {},
        aiSuggestedFolder: '科技',
        onAcceptAiSuggestedFolder: () => selected++,
        aiNewFolder: '机器学习',
        onAcceptAiNewFolder: () => created++,
      ),
    );
    expect(find.text('AI 分类建议'), findsOneWidget);
    expect(find.text('选择分类「科技」'), findsOneWidget);
    expect(find.text('新建分类「机器学习」'), findsOneWidget);
    expect(find.text('选择'), findsOneWidget);
    expect(find.text('新增'), findsOneWidget);

    await tester.tap(find.text('选择'));
    await tester.pump();
    expect(selected, 1);
    expect(created, 0);

    await tester.tap(find.text('新增'));
    await tester.pump();
    expect(created, 1);
  });

  testWidgets('只有新分类建议时也能单独显示', (tester) async {
    var created = 0;
    await pump(
      tester,
      FolderPicker(
        folders: const ['科技'],
        selected: null,
        onSelected: (_) {},
        onNewFolder: () {},
        aiNewFolder: '机器学习',
        onAcceptAiNewFolder: () => created++,
      ),
    );
    expect(find.text('选择分类「科技」'), findsNothing);
    expect(find.text('新建分类「机器学习」'), findsOneWidget);
    await tester.tap(find.text('新增'));
    await tester.pump();
    expect(created, 1);
  });
}
