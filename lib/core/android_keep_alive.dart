import 'dart:io';

import 'package:flutter/services.dart';

/// Android 侧的前台服务保活（Kotlin 实现）。
class AndroidKeepAlive {
  AndroidKeepAlive._();

  static const MethodChannel _channel = MethodChannel('ykt/keepalive');

  static bool get supported => Platform.isAndroid;

  static Future<bool> start() async {
    if (!supported) return false;
    try {
      final result = await _channel.invokeMethod<bool>('start');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stop() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<bool>('stop');
    } catch (_) {
      // 服务没起过就忽略
    }
  }

  /// 服务是否真的在跑（用于设置页/自检显示真实状态）。
  static Future<bool> isRunning() async {
    if (!supported) return false;
    try {
      final result = await _channel.invokeMethod<bool>('isRunning');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hasNotificationPermission() async {
    if (!supported) return true;
    try {
      final result = await _channel.invokeMethod<bool>('hasNotificationPermission');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }
}
