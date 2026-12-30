import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/translation_view_bar.dart';

Future<void> pumpBar(
  WidgetTester tester, {
  required WebTrView selected,
  required ValueChanged<WebTrView> onChanged,
  AppPalette palette = AppPalette.light,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(palette),
      home: Scaffold(
        body: TranslationViewBar(selected: selected, onChanged: onChanged),
      ),
    ),
  );
}

void main() {
  testWidgets('三档直接摆在页面上，不用进二级菜单', (tester) async {
    await pumpBar(tester, selected: WebTrView.bilingual, onChanged: (_) {});

    expect(find.text('双语'), findsOneWidget);
    expect(find.text('仅译文'), findsOneWidget);
    expect(find.text('原文'), findsOneWidget);
  });

  testWidgets('点哪一档就回调哪一档', (tester) async {
    final picked = <WebTrView>[];
    await pumpBar(tester, selected: WebTrView.bilingual, onChanged: picked.add);

    await tester.tap(find.text('仅译文'));
    await tester.tap(find.text('原文'));
    await tester.tap(find.text('双语'));
    await tester.pumpAndSettle();

    expect(picked, [WebTrView.translated, WebTrView.hidden, WebTrView.bilingual]);
  });

  testWidgets('选中的那档用强调色、加粗', (tester) async {
    await pumpBar(tester, selected: WebTrView.translated, onChanged: (_) {});

    Color? colorOf(String label) {
      final text = tester.widget<Text>(find.text(label));
      return text.style?.color;
    }

    final p = AppPalette.light;
    expect(colorOf('仅译文'), p.accent);
    expect(colorOf('双语'), p.muted);
    expect(colorOf('原文'), p.muted);
    expect(tester.widget<Text>(find.text('仅译文')).style?.fontWeight, FontWeight.w600);
  });

  testWidgets('暗色主题下用暗色调色板', (tester) async {
    await pumpBar(
      tester,
      selected: WebTrView.hidden,
      onChanged: (_) {},
      palette: AppPalette.dark,
    );
    expect(tester.widget<Text>(find.text('原文')).style?.color, AppPalette.dark.accent);
    expect(tester.widget<Text>(find.text('双语')).style?.color, AppPalette.dark.muted);
  });
}
