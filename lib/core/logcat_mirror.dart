import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// 把 App 内部日志镜像到 Android logcat（tag `YktApp`）。
///
/// release 包不允许 `run-as` 读沙盒文件，调试时只能靠 logcat；
/// 这里做一次通道转发，失败就静默放弃，绝不影响业务。
class LogcatMirror {
  LogcatMirror._();

  static const MethodChannel _channel = MethodChannel('ykt/diag');
  static final List<String> _pending = [];
  static bool _scheduled = false;
  static bool _broken = false;

  static bool get supported => Platform.isAndroid;

  static void write(String line) {
    if (!supported || _broken) return;
    _pending.add(line);
    if (_pending.length > 200) _pending.removeAt(0);
    if (_scheduled) return;
    _scheduled = true;
    // 合并成一次调用，避免每条日志都过通道。
    Timer(const Duration(milliseconds: 400), _flush);
  }

  static Future<void> _flush() async {
    _scheduled = false;
    if (_pending.isEmpty) return;
    final batch = _pending.join('\n');
    _pending.clear();
    try {
      await _channel.invokeMethod<void>('log', {'text': batch});
    } catch (_) {
      _broken = true;
    }
  }
}
