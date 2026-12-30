import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:modu/ui/web_page.dart';
import 'package:modu/ui/webview_js.dart';

void main() {
  group('内嵌浏览器抓取结果解析', () {
    test('Android：evaluateJavascript 返回的是 JSON 编码后的字符串', () {
      // 页面里 return [[0,"第一段",1],...]，Android 再套一层 JSON 编码
      final raw = jsonEncode(jsonEncode([
        [0, '第一段'],
        [1, 'second paragraph'],
      ]));
      expect(parseWebTextUnits(raw), const [
        WebTextUnit(id: 0, text: '第一段'),
        WebTextUnit(id: 1, text: 'second paragraph'),
      ]);
    });

    test('iOS/macOS：WKWebView 直接返回字符串', () {
      final raw = jsonEncode([
        [7, '文字'],
      ]);
      expect(parseWebTextUnits(raw), const [WebTextUnit(id: 7, text: '文字')]);
    });

    test('已经是 List 时直接可用（原生返回的情况）', () {
      final raw = [
        [3, 'aaa'],
      ];
      expect(parseWebTextUnits(raw), const [WebTextUnit(id: 3, text: 'aaa')]);
    });

    test('空页面 / 异常返回不抛异常', () {
      expect(parseWebTextUnits(jsonEncode(jsonEncode(const []))), isEmpty);
      expect(parseWebTextUnits('null'), isEmpty);
      expect(parseWebTextUnits(''), isEmpty);
      expect(parseWebTextUnits(null), isEmpty);
      expect(parseWebTextUnits(42), isEmpty);
      expect(parseWebTextUnits(jsonEncode({'oops': 1})), isEmpty);
    });

    test('丢掉脏项：空文本、非数字 id、结构不对的', () {
      final raw = jsonEncode(jsonEncode([
        [1, ''],
        ['x', '有 id 不是数字'],
        [2, 'ok'],
        ['只有一项'],
        {'id': 3, 'text': 'map 形态'},
        {'text': '缺 id'},
      ]));
      expect(parseWebTextUnits(raw), const [
        WebTextUnit(id: 2, text: 'ok'),
        WebTextUnit(id: 3, text: 'map 形态'),
      ]);
    });
  });
  group('视口窗口懒翻译', () {
    test('collectWindow 返回的 units/tick 能解析（含 Android 双层编码）', () {
      final raw = jsonEncode(jsonEncode({
        'units': [
          [4, '当前窗口第一段'],
          [5, '当前窗口第二段'],
        ],
        'tick': 9,
      }));
      final res = parseWebWindowResult(raw);
      expect(res.tick, 9);
      expect(res.units, const [
        WebTextUnit(id: 4, text: '当前窗口第一段'),
        WebTextUnit(id: 5, text: '当前窗口第二段'),
      ]);
    });

    test('兼容直接 Map / 空值', () {
      final res = parseWebWindowResult({
        'units': [
          [1, 'ok'],
        ],
        'tick': 2,
      });
      expect(res.tick, 2);
      expect(res.units, const [WebTextUnit(id: 1, text: 'ok')]);
      expect(parseWebWindowResult(null).units, isEmpty);
      expect(parseWebWindowResult('null').tick, -1);
    });

    test('页面脚本带滚动监听和视口窗口收集', () {
      final js = buildInstallJs();
      expect(js.contains('collectWindow'), isTrue);
      expect(js.contains('getBoundingClientRect'), isTrue);
      expect(js.contains("addEventListener('scroll'"), isTrue);
      expect(js.contains('scrollTick'), isTrue);
      // 轻量调用不再每次重塞整段安装脚本
      final call = buildCollectWindowJs(12);
      expect(call.length, lessThan(300));
      expect(call.contains('collectWindow'), isTrue);
      expect(buildInjectJs({1: '译文'}).length, lessThan(200));
    });
  });

}
