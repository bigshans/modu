import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/ui/vim_keys.dart';

void main() {
  test('j/k 上下移动，方向键等价', () {
    expect(vimActionFor(LogicalKeyboardKey.keyJ), VimAction.down);
    expect(vimActionFor(LogicalKeyboardKey.keyK), VimAction.up);
    expect(vimActionFor(LogicalKeyboardKey.arrowDown), VimAction.down);
    expect(vimActionFor(LogicalKeyboardKey.arrowUp), VimAction.up);
  });

  test('常用动作', () {
    expect(vimActionFor(LogicalKeyboardKey.enter), VimAction.open);
    expect(vimActionFor(LogicalKeyboardKey.keyO), VimAction.open);
    expect(vimActionFor(LogicalKeyboardKey.escape), VimAction.back);
    expect(vimActionFor(LogicalKeyboardKey.keyM), VimAction.toggleRead);
    expect(vimActionFor(LogicalKeyboardKey.keyS), VimAction.toggleStar);
    expect(vimActionFor(LogicalKeyboardKey.keyR), VimAction.refresh);
    expect(vimActionFor(LogicalKeyboardKey.keyT), VimAction.translate);
    expect(vimActionFor(LogicalKeyboardKey.slash), VimAction.search);
    expect(vimActionFor(LogicalKeyboardKey.question), VimAction.help);
    expect(vimActionFor(LogicalKeyboardKey.keyD), VimAction.halfDown);
    expect(vimActionFor(LogicalKeyboardKey.keyU), VimAction.halfUp);
  });

  test('带修饰键的放行给原有快捷键', () {
    expect(vimActionFor(LogicalKeyboardKey.keyJ, control: true), isNull);
    expect(vimActionFor(LogicalKeyboardKey.keyR, meta: true), isNull);
    expect(vimActionFor(LogicalKeyboardKey.keyS, alt: true), isNull);
  });

  test('g / G 单独识别', () {
    expect(vimActionFor(LogicalKeyboardKey.keyG), isNull, reason: 'g 由连按逻辑处理');
    expect(isPlainG(LogicalKeyboardKey.keyG), isTrue);
    expect(isShiftG(LogicalKeyboardKey.keyG, shift: true), isTrue);
    expect(isShiftG(LogicalKeyboardKey.keyG, shift: false), isFalse);
  });

  test('没绑定的键不管', () {
    expect(vimActionFor(LogicalKeyboardKey.keyZ), isNull);
    expect(vimActionFor(LogicalKeyboardKey.f5), isNull);
  });
}
