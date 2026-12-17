import 'dart:typed_data';

import 'package:flutter/services.dart';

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
}
