import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 临时诊断日志：release 包看不到 print 输出，把关键状态写进
/// `/sdcard/Android/data/<pkg>/files/diag.log`，用 adb 拉下来看。
class Diag {
  static File? _file;
  static bool _disabled = false;

  static Future<File?> _target() async {
    if (_file != null) return _file;
    if (_disabled) return null;
    try {
      // getExternalStorageDirectory 只有 Android 有实现，别的平台会直接抛错
      final dir = (Platform.isAndroid ? await getExternalStorageDirectory() : null) ??
          await getApplicationSupportDirectory();
      _file = File(p.join(dir.path, 'diag.log'));
      return _file;
    } catch (_) {
      _disabled = true;
      return null;
    }
  }

  static Future<void> log(String message) async {
    try {
      final f = await _target();
      if (f == null) return;
      if (await f.exists() && await f.length() > 256 * 1024) {
        await f.delete();
      }
      await f.writeAsString(
        '${DateTime.now().toIso8601String()} $message\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {}
  }
}
