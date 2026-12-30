import 'package:flutter/services.dart';

/// Vim 风格的按键意图。把「按键 → 意图」抽出来单独测，窗口里只负责执行。
enum VimAction {
  down,
  up,
  open,
  back,
  refresh,
  toggleRead,
  toggleStar,
  search,
  help,
  translate,
  halfDown,
  halfUp,
  top,
  bottom,
}

/// 只认单键（不带 Ctrl/Cmd/Alt），带修饰键的一律放行给原有快捷键。
/// `g` 单独返回 null，由调用方处理 `gg` 的连按。
VimAction? vimActionFor(
  LogicalKeyboardKey key, {
  bool control = false,
  bool meta = false,
  bool alt = false,
}) {
  if (control || meta || alt) return null;

  return switch (key) {
    LogicalKeyboardKey.keyJ || LogicalKeyboardKey.arrowDown => VimAction.down,
    LogicalKeyboardKey.keyK || LogicalKeyboardKey.arrowUp => VimAction.up,
    LogicalKeyboardKey.keyD => VimAction.halfDown,
    LogicalKeyboardKey.keyU => VimAction.halfUp,
    LogicalKeyboardKey.enter || LogicalKeyboardKey.keyO => VimAction.open,
    LogicalKeyboardKey.escape => VimAction.back,
    LogicalKeyboardKey.keyR => VimAction.refresh,
    LogicalKeyboardKey.keyM => VimAction.toggleRead,
    LogicalKeyboardKey.keyS => VimAction.toggleStar,
    LogicalKeyboardKey.slash => VimAction.search,
    LogicalKeyboardKey.question => VimAction.help,
    LogicalKeyboardKey.keyT => VimAction.translate,
    _ => null,
  };
}

/// 判断这次按键是不是 `G`（Shift+g）：列表最后一条 / 正文到底
bool isShiftG(LogicalKeyboardKey key, {bool shift = false}) =>
    key == LogicalKeyboardKey.keyG && shift;

/// 判断这次按键是不是小写 `g`：用来识别连按的 `gg`
bool isPlainG(LogicalKeyboardKey key, {bool shift = false}) =>
    key == LogicalKeyboardKey.keyG && !shift;
