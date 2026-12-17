import 'dart:io';

import 'package:file_picker/file_picker.dart';

import 'prefs.dart';

/// 导出目录偏好：默认在应用文档目录下，可自定义。
class StoragePrefs {
  StoragePrefs._();

  static const _dirKey = 'export.custom_dir';

  static String? get customDir {
    final value = Prefs.getString(_dirKey);
    return (value == null || value.isEmpty) ? null : value;
  }

  static Future<void> setCustomDir(String? path) async {
    if (path == null || path.isEmpty) {
      await Prefs.remove(_dirKey);
    } else {
      await Prefs.setString(_dirKey, path);
    }
  }

  /// 弹系统目录选择器；返回 null 表示用户取消。
  static Future<String?> pickDirectory() async {
    try {
      return await FilePicker.getDirectoryPath(
        dialogTitle: '选择导出目录',
      );
    } catch (_) {
      return null;
    }
  }

  /// 实际使用的导出目录：自定义优先，不可写时回退默认。
  static Future<Directory> resolveExportDir(Directory fallback) async {
    final custom = customDir;
    if (custom != null && custom.isNotEmpty) {
      final dir = Directory(custom);
      try {
        if (!await dir.exists()) await dir.create(recursive: true);
        // 试写一个文件确认真的可写（iOS 沙盒外的目录可能失去授权）
        final probe = File('${dir.path}/.ykt_write_test');
        await probe.writeAsString('ok');
        await probe.delete();
        return dir;
      } catch (_) {
        return fallback;
      }
    }
    return fallback;
  }
}
