import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/http.dart';
import '../core/log.dart';
import '../core/servers.dart';

/// 服务端推送的一条课堂消息。op 为原始消息类型。
class ClassroomEvent {
  ClassroomEvent(this.op, this.raw);

  final String op;
  final Map<String, dynamic> raw;

  String? get problemId {
    final problem = raw['problem'];
    if (problem is Map) {
      final id = problem['prob'] ?? problem['problemId'];
      if (id != null) return id.toString();
    }
    final direct = raw['prob'];
    return direct?.toString();
  }

  int? get limitSeconds {
    final problem = raw['problem'];
    if (problem is Map && problem['limit'] is num) return (problem['limit'] as num).toInt();
    if (raw['limit'] is num) return (raw['limit'] as num).toInt();
    return null;
  }

  int? get extendSeconds {
    final problem = raw['problem'];
    if (problem is Map && problem['extend'] is num) return (problem['extend'] as num).toInt();
    return null;
  }

  int? get dtMs => _toInt(raw['dt']);

  /// 实时翻页页码，从 1 开始。
  ///
  /// 不同服务版本把页码放在不同位置：顶层 `slideindex`、顶层 `si`、
  /// 或 `slide.si`。三个都要认，否则跟随老师永远停在第一页。
  int? get slideNumber {
    for (final candidate in [
      raw['slideindex'],
      raw['si'],
      raw['slideIndex'],
      raw['index'],
    ]) {
      final value = _toInt(candidate);
      if (value != null && value > 0) return value;
    }
    final slide = raw['slide'];
    if (slide is Map) {
      for (final key in ['si', 'index', 'slideindex']) {
        final value = _toInt(slide[key]);
        if (value != null && value > 0) return value;
      }
    }
    return null;
  }

  String? get presentationId {
    for (final candidate in [raw['presentation'], raw['pres']]) {
      final text = candidate?.toString().trim();
      if (text != null && text.isNotEmpty) return text;
    }
    final slide = raw['slide'];
    if (slide is Map) {
      final text = slide['pres']?.toString().trim();
      if (text != null && text.isNotEmpty) return text;
    }
    return null;
  }

  List<Map<String, dynamic>> get timeline {
    final rawTimeline = raw['timeline'];
    if (rawTimeline is! List) return const [];
    final result = <Map<String, dynamic>>[];
    for (final item in rawTimeline) {
      if (item is Map) result.add(Map<String, dynamic>.from(item));
    }
    return result;
  }

  double? get centerLat {
    final value = raw['centerLat'];
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  double? get centerLng {
    final value = raw['centerLng'];
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  static int? _toInt(dynamic value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }
}

enum SocketState { idle, connecting, connected, closed }

/// 单堂课的 WebSocket 连接。重连策略由上层控制器决定。
class ClassroomSocket {
  ClassroomSocket({
    required this.server,
    required this.uid,
    required this.lessonId,
    required this.lessonToken,
    required this.cookieHeader,
  });

  final RainServer server;
  final String uid;
  final String lessonId;
  final String lessonToken;
  final String cookieHeader;

  WebSocket? _socket;
  final StreamController<ClassroomEvent> _events = StreamController<ClassroomEvent>.broadcast();
  final StreamController<SocketState> _states = StreamController<SocketState>.broadcast();
  final List<ClassroomEvent> _history = [];

  SocketState _state = SocketState.idle;

  SocketState get state => _state;

  Stream<ClassroomEvent> get events => _events.stream;

  Stream<SocketState> get states => _states.stream;

  /// 最近收到的消息（重连后可用于恢复开放题目 / 课件状态）。
  List<ClassroomEvent> get history => List.unmodifiable(_history);

  void _setState(SocketState state) {
    _state = state;
    if (!_states.isClosed) _states.add(state);
  }

  Future<void> connect() async {
    if (_state == SocketState.connecting || _state == SocketState.connected) return;
    _setState(SocketState.connecting);
    try {
      final socket = await WebSocket.connect(
        server.wsUrl,
        headers: {
          'cookie': cookieHeader,
          'user-agent': RainHeaders.userAgent,
          'origin': server.baseUrl,
        },
        compression: CompressionOptions.compressionDefault,
      ).timeout(const Duration(seconds: 12));
      // 协议层心跳：保 NAT 映射、及时发现死链，不依赖业务协议是否支持 ping。
      socket.pingInterval = const Duration(seconds: 30);
      _socket = socket;
      _setState(SocketState.connected);
      socket.listen(
        _onData,
        onError: (Object error) {
          Log.w('课堂连接异常：$error');
          _setState(SocketState.closed);
        },
        onDone: () {
          _setState(SocketState.closed);
        },
        cancelOnError: true,
      );
      hello();
    } catch (e) {
      Log.w('课堂连接失败：$e');
      _setState(SocketState.closed);
      rethrow;
    }
  }

  /// 进入课堂：后续消息才会推送当前状态。
  void hello() {
    send({
      'op': 'hello',
      'userid': uid,
      'role': 'student',
      'auth': lessonToken,
      'lessonid': lessonId,
    });
  }

  void send(Map<String, dynamic> payload) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return;
    try {
      socket.add(jsonEncode(payload));
    } catch (e) {
      Log.w('课堂消息发送失败：$e');
    }
  }

  void leave() {
    send({'op': 'leavelesson', 'lessonid': lessonId});
  }

  void _onData(dynamic data) {
    if (data is! String) return;
    Map<String, dynamic>? decoded;
    try {
      final value = jsonDecode(data);
      if (value is Map) decoded = Map<String, dynamic>.from(value);
    } catch (_) {
      return;
    }
    final op = (decoded?['op'] ?? '').toString();
    if (op.isEmpty || decoded == null) return;
    if (op == 'slide' || op == 'slidenav') {
      // 翻页事件必须留痕，否则"跟随老师不生效"这类问题没法查。
      Log.ws(op, detail: 'si=${decoded['si'] ?? (decoded['slide'] is Map ? (decoded['slide'] as Map)['si'] : null)} '
          'pres=${decoded['presentation'] ?? decoded['pres'] ?? (decoded['slide'] is Map ? (decoded['slide'] as Map)['pres'] : null)}');
    } else if (op == 'hello' || op == 'showpresentation' || op == 'notification') {
      // hello 里带着课件 ID / 时间线，把它截断记下来，方便定位课件为什么没加载。
      var detail = decoded.toString();
      if (detail.length > 800) detail = '${detail.substring(0, 800)}…';
      Log.ws(op, detail: detail);
    } else {
      Log.ws(op, detail: decoded['message']?.toString());
    }
    final event = ClassroomEvent(op, decoded);
    if (_history.length > 80) _history.removeAt(0);
    _history.add(event);
    if (!_events.isClosed) _events.add(event);
  }

  Future<void> close() async {
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        leave();
        await socket.close();
      } catch (_) {}
    }
    _setState(SocketState.closed);
  }

  Future<void> dispose() async {
    await close();
    if (!_events.isClosed) await _events.close();
    if (!_states.isClosed) await _states.close();
  }
}
