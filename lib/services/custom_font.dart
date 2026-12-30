import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 自定义正文字体：用户选一个本地字体文件，拷进 app 目录再用 FontLoader 注册。
///
/// 之所以要拷贝而不是直接引用原路径：Android 的 SAF 给的是临时授权，
/// 原文件被删/移动后就会失效；拷一份才算是「设置里选过的字体」。
class CustomFont {
  static const family = 'ReaderFontCustom';

  /// 注册成功的家族名（未加载时为空）
  static String? loadedFamily;
  static String? loadedPath;

  static const _allowed = {'ttf', 'otf', 'ttc', 'woff', 'woff2'};

  static bool looksLikeFont(String path) =>
      _allowed.contains(p.extension(path).toLowerCase().replaceFirst('.', ''));

  /// 把用户选的文件拷到应用目录并返回新路径
  static Future<String> importFile(String sourcePath) async {
    final dir = await getApplicationSupportDirectory();
    final fontsDir = Directory(p.join(dir.path, 'fonts'));
    await fontsDir.create(recursive: true);

    final ext = p.extension(sourcePath).toLowerCase();
    final target = p.join(fontsDir.path, 'reader$ext');
    // 覆盖旧的，避免越攒越多
    for (final old in fontsDir.listSync().whereType<File>()) {
      if (old.path != target) {
        try {
          old.deleteSync();
        } catch (_) {}
      }
    }
    await File(sourcePath).copy(target);
    return target;
  }

  /// 注册字体。成功返回家族名，失败抛出可读的错误。
  static Future<String> load(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      throw const FormatException('字体文件不见了，请重新选择');
    }
    final bytes = await file.readAsBytes();
    if (bytes.length < 4) throw const FormatException('字体文件为空');

    // 真正校验一下是不是字体：sfnt / ttc / woff 的魔数
    if (!_isFontBytes(bytes)) {
      throw const FormatException('这不是有效的字体文件（支持 ttf / otf / ttc / woff）');
    }

    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)));
    await loader.load();

    loadedFamily = family;
    loadedPath = path;
    return family;
  }

  static bool _isFontBytes(Uint8List b) {
    if (b.length < 4) return false;
    final magic = (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
    return magic == 0x00010000 || // TrueType
        magic == 0x4F54544F || // 'OTTO' CFF
        magic == 0x74746366 || // 'ttcf' collection
        magic == 0x774F4646 || // 'wOFF'
        magic == 0x774F4632; // 'wOF2'
  }

  /// 打开系统文件选择器，返回选中的文件路径
  static Future<String?> pickFile() async {
    const typeGroup = XTypeGroup(
      label: '字体文件',
      extensions: ['ttf', 'otf', 'ttc', 'woff', 'woff2'],
    );
    final file = await openFile(acceptedTypeGroups: const [typeGroup]);
    return file?.path;
  }
}
