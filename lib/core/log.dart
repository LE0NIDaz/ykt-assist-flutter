import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'logcat_mirror.dart';

class LogLine {
  LogLine(this.time, this.level, this.message);

  final DateTime time;
  final String level;
  final String message;

  String get timeText {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  /// 写入文件时带日期与毫秒，便于对上真实时间。
  String get fileText {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}:${two(time.second)}.'
        '${time.millisecond.toString().padLeft(3, '0')} [$level] $message';
  }

  @override
  String toString() => '$timeText [$level] $message';
}

/// 日志：内存保留最近若干条给界面看，同时追加写入应用文档目录。
///
/// 写入文件的内容里不包含 Cookie、Bearer、lessonToken、密码或请求体，
/// 只有路径、状态码、业务码和错误摘要，方便直接发给别人排查。
class Log {
  static const int _maxMemory = 600;
  static const int _maxFileBytes = 512 * 1024;

  static final List<LogLine> _lines = [];
  static final StreamController<void> _changes = StreamController<void>.broadcast();

  static IOSink? _sink;
  static File? _file;

  /// 日志文件绝对路径；为空表示日志文件不可用。
  static String? filePath;

  static List<LogLine> get lines => List.unmodifiable(_lines);
  static Stream<void> get changes => _changes.stream;
  static bool get fileReady => _file != null;

  static Future<void> init() async {
    if (_file != null) return;
    try {
      final base = await getApplicationDocumentsDirectory();
      final dir = Directory('${base.path}/logs');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final file = File('${dir.path}/app.log');
      if (await file.exists() && await file.length() > _maxFileBytes) {
        final old = File('${dir.path}/app.old.log');
        if (await old.exists()) await old.delete();
        await file.rename(old.path);
      }
      _file = file;
      _sink = file.openWrite(mode: FileMode.append);
      filePath = file.path;
      i('=== 启动 ${DateTime.now().toIso8601String()} ===');
    } catch (e) {
      // 日志写不了不能影响主流程。
      _file = null;
      _sink = null;
      filePath = null;
    }
  }

  static void _add(String level, String message) {
    final line = LogLine(DateTime.now(), level, message);
    _lines.add(line);
    if (_lines.length > _maxMemory) {
      _lines.removeRange(0, _lines.length - _maxMemory);
    }
    if (!_changes.isClosed) _changes.add(null);
    LogcatMirror.write(line.fileText);
    try {
      final sink = _sink;
      if (sink != null) {
        sink.writeln(line.fileText);
        sink.flush();
      }
    } catch (_) {
      // 忽略写入失败。
    }
  }

  static void i(String message) => _add('I', message);

  static void w(String message) => _add('W', message);

  static void e(String message) => _add('E', message);

  /// 网络请求摘要：只记方法、路径、状态码、业务码和耗时。
  static void net(
    String method,
    String path, {
    int? status,
    int? code,
    String? message,
    int? elapsedMs,
  }) {
    final parts = <String>[method.toUpperCase(), path];
    if (status != null) parts.add('HTTP $status');
    if (code != null) parts.add('code=$code');
    if (elapsedMs != null) parts.add('${elapsedMs}ms');
    if (message != null && message.trim().isNotEmpty) parts.add(_clip(message));
    _add('N', parts.join(' '));
  }

  /// WebSocket 事件摘要。
  static void ws(String op, {String? detail}) {
    _add('W', detail == null ? 'WS $op' : 'WS $op $detail');
  }

  static String _clip(String text) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= 120 ? flat : '${flat.substring(0, 120)}…';
  }

  static Future<void> clear() async {
    _lines.clear();
    if (!_changes.isClosed) _changes.add(null);
    try {
      await _sink?.flush();
      await _sink?.close();
    } catch (_) {}
    _sink = null;
    try {
      final file = _file;
      if (file != null) {
        await file.writeAsString('');
        _sink = file.openWrite(mode: FileMode.append);
      }
    } catch (_) {}
    i('日志已清空');
  }

  /// 整份日志文本，用于复制。
  static String dump() => _lines.map((e) => e.fileText).join('\n');

  // ---------- 失败请求（给诊断页用，保留服务端原话） ----------

  static const int _maxFailures = 30;
  static final List<FailureRecord> _failures = [];

  static List<FailureRecord> get failures => List.unmodifiable(_failures);

  /// 记录一次失败的请求，body 截断到 1200 字，便于远程排查。
  static void recordFailure({
    required String method,
    required String path,
    int? status,
    int? code,
    String? body,
  }) {
    var text = body ?? '';
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.length > 1200) text = '${text.substring(0, 1200)}…';
    _failures.insert(
      0,
      FailureRecord(
        time: DateTime.now(),
        method: method.toUpperCase(),
        path: path,
        status: status,
        code: code,
        body: text,
      ),
    );
    if (_failures.length > _maxFailures) {
      _failures.removeRange(_maxFailures, _failures.length);
    }
    // 同时写进日志文件，方便直接发文件。
    _add('F', '$method $path status=$status code=$code ${_clip(text)}');
    if (!_changes.isClosed) _changes.add(null);
  }

  static void clearFailures() {
    _failures.clear();
    if (!_changes.isClosed) _changes.add(null);
  }

  static String dumpFailures() =>
      _failures.map((e) => '${e.timeText} ${e.method} ${e.path}\n'
          'status=${e.status} code=${e.code}\n${e.body}\n').join('\n');
}

class FailureRecord {
  FailureRecord({
    required this.time,
    required this.method,
    required this.path,
    required this.status,
    required this.code,
    required this.body,
  });

  final DateTime time;
  final String method;
  final String path;
  final int? status;
  final int? code;
  final String body;

  String get timeText {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}
