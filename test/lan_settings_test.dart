import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/services/lan_payload.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:modu/ui/lan_settings_page.dart';

void main() {
  test('LanBundle 带上可同步设置，设备相关的不带', () {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('themeMode', 'dark');
    db.setSetting('customFontPath', '/font.ttf');
    db.setSetting('contentVersion', '9');
    final bundle = LanBundle.fromDb(db);
    expect(bundle.settings['themeMode'], 'dark');
    expect(bundle.settings.containsKey('customFontPath'), isFalse);
    expect(bundle.settings.containsKey('contentVersion'), isFalse);

    final back = LanBundle.decode(bundle.encode());
    expect(back.settings['themeMode'], 'dark');
    db.close();
  });

  test('设置项同步：只带白名单、不认识的 key 不写', () {
    expect(isLanSyncSettingKey('themeMode'), isTrue);
    expect(isLanSyncSettingKey('proxy'), isTrue);
    expect(isLanSyncSettingKey('aiKey_deepseek'), isTrue);
    expect(isLanSyncSettingKey('aiModel_custom'), isTrue);
    expect(isLanSyncSettingKey('customFontPath'), isFalse);
    expect(isLanSyncSettingKey('contentVersion'), isFalse);
    expect(isLanSyncSettingKey('rsshubRadarRules'), isFalse);
  });

  testWidgets('设置挑选页只返回勾选项，敏感值隐藏', (tester) async {
    tester.view.physicalSize = const Size(700, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    Map<String, String>? result;

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async {
            result = await Navigator.of(context).push<Map<String, String>>(
              MaterialPageRoute(
                builder: (_) => const LanSettingsPickPage(
                  peerSettings: {
                    'themeMode': 'dark',
                    'proxy': '127.0.0.1:7890',
                    'openaiKey': 'sk-1234567890',
                    'unknownKey': 'x',
                  },
                  localSettings: {
                    'themeMode': 'light',
                    'proxy': '127.0.0.1:7890',
                  },
                ),
              ),
            );
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 不认识的 key 不出现；敏感值只露头尾
    expect(find.textContaining('unknownKey'), findsNothing);
    expect(find.textContaining('sk-1234567890'), findsNothing);
    expect(find.textContaining('sk-1'), findsOneWidget);
    // 变化项默认选中，相同项默认不选
    expect(find.textContaining('已选 2 项'), findsOneWidget);
    expect(find.textContaining('本机 浅色 → 对方 深色'), findsOneWidget);

    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已选 3 项'), findsOneWidget);

    await tester.tap(find.text('采用选中的'));
    await tester.pumpAndSettle();
    expect(result, {
      'themeMode': 'dark',
      'proxy': '127.0.0.1:7890',
      'openaiKey': 'sk-1234567890',
    });
  });
}
