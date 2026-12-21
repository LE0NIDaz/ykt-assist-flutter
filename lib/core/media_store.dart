import 'dart:typed_data';

import 'package:flutter/services.dart';

class SavedFile {
  SavedFile(this.path, this.uri);

  /// 给用户看的相对路径（例如 Download/雨课堂助手/xxx.apk）。
  final String path;

  /// Android 的 content:// 地址（用于拉起安装器）；其它平台为 null。
  final String? uri;
}

/// 把文件写进系统公共目录（Android 走 MediaStore）：
/// 图片进相册 Pictures/雨课堂助手，其它文件进 Download/雨课堂助手。
class MediaStore {
  MediaStore._();

  static const MethodChannel _channel = MethodChannel('ykt/storage');

  /// 返回系统给的相对路径；不支持的平台/失败返回 null。
  static Future<String?> saveImage(Uint8List bytes, String name) async {
    try {
      return await _channel.invokeMethod<String>('saveImage', {
        'bytes': bytes,
        'name': name,
        'mime': 'image/jpeg',
      });
    } catch (_) {
      return null;
    }
  }

  static Future<String?> saveFile(Uint8List bytes, String name, String mime) async {
    try {
      return await _channel.invokeMethod<String>('saveFile', {
        'bytes': bytes,
        'name': name,
        'mime': mime,
      });
    } catch (_) {
      return null;
    }
  }

  /// 保存 APK 到 Download/雨课堂助手，同时返回安装器需要的 content uri。
  static Future<SavedFile?> saveApk(Uint8List bytes, String name) async {
    try {
      final raw = await _channel.invokeMethod<Map>('saveApk', {
        'bytes': bytes,
        'name': name,
        'mime': 'application/vnd.android.package-archive',
      });
      if (raw == null) return null;
      final path = '${raw['path'] ?? ''}';
      if (path.isEmpty) return null;
      return SavedFile(path, raw['uri']?.toString());
    } catch (_) {
      return null;
    }
  }

  static Future<bool> installApk(String uri) async {
    try {
      final ok = await _channel.invokeMethod<bool>('installApk', {'uri': uri});
      return ok == true;
    } catch (_) {
      return false;
    }
  }
}
