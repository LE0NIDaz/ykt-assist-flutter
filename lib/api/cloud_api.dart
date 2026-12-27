import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../core/errors.dart';
import '../state/cloud_config.dart';

/// 云端助手的 HTTP 客户端（自建服务器，不走雨课堂的 cookie）。
class CloudApi {
  CloudApi(this.config);

  final CloudConfig config;

  Dio _buildDio({required bool direct}) {
    final dio = Dio(
      BaseOptions(
        baseUrl: config.normalizedUrl,
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 20),
        headers: {'X-Token': config.token},
        validateStatus: (_) => true,
      ),
    );
    if (direct) {
      // 不走系统/平台的本地 HTTP 代理（有些代理 App 的端口是动态的，切换后会留下
      // 失效的本地端口缓存，导致一直 Connection refused）。开 TUN/VPN 时直连仍然走 VPN。
      dio.httpClientAdapter = IOHttpClientAdapter(createHttpClient: () {
        final client = HttpClient();
        client.findProxy = (uri) => 'DIRECT';
        return client;
      });
    }
    return dio;
  }

  /// 网络抖动（比如切代理、切后台）时自动重试：先直连（绕开本地代理缓存），
  /// 失败再试一次平台默认（给只能走系统代理的网络留后路），最后再直连一次。
  Future<Response<dynamic>> _send(String path, {Map<String, dynamic>? body}) async {
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final dio = _buildDio(direct: attempt != 1);
        return body == null
            ? await dio.get<dynamic>(path)
            : await dio.post<dynamic>(path, data: body);
      } on DioException catch (e) {
        lastError = e;
        final retryable = e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.unknown;
        if (!retryable || attempt == 2) break;
        await Future<void>.delayed(Duration(milliseconds: attempt == 0 ? 300 : 900));
      }
    }
    throw RainException(
      '连不上服务器（${config.normalizedUrl}）：${_describe(lastError)}',
    );
  }

  String _describe(Object? error) {
    if (error is DioException) {
      final inner = error.error?.toString() ?? error.message ?? error.type.name;
      return inner;
    }
    return error?.toString() ?? '未知错误';
  }

  Future<Map<String, dynamic>> _get(String path) async {
    final response = await _send(path);
    return _unwrap(response);
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final response = await _send(path, body: body);
    return _unwrap(response);
  }

  Map<String, dynamic> _unwrap(Response<dynamic> response) {
    if (response.statusCode == 401) {
      throw RainException('口令不正确');
    }
    final data = response.data;
    if (data is Map) {
      return Map<String, dynamic>.from(data);
    }
    throw RainException('服务器返回了意外的内容（HTTP ${response.statusCode}）');
  }

  /// 首次初始化：给还没设过口令的 Worker 设置访问口令（POST /setup）。
  /// 成功返回 null，失败返回提示文字。
  Future<String?> setup(String token) async {
    final response = await _send('/setup', body: {'token': token});
    Map<String, dynamic> data;
    try {
      data = _unwrap(response);
    } on RainException catch (e) {
      return e.message;
    }
    if (response.statusCode == 200 && data['ok'] == true) return null;
    return (data['error'] ?? '设置口令失败（HTTP ${response.statusCode}）').toString();
  }

  /// 自检：DNS/TCP/TLS/接口/签到演练。
  Future<List<CloudCheckItem>> health() async {
    final data = await _get('/api/health');
    final items = (data['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => CloudCheckItem(
              name: (e['name'] ?? '').toString(),
              ok: e['ok'] == true,
              detail: (e['detail'] ?? '').toString(),
              ms: e['ms'] is num ? (e['ms'] as num).toInt() : 0,
            ))
        .toList();
    return items;
  }

  /// 运行状态 + 最近事件。
  Future<Map<String, dynamic>> status() => _get('/api/status');

  /// 总开关 / 单账号开关。
  Future<void> setEnabled({required bool enabled, String? account, bool? accountEnabled}) async {
    await _post('/api/settings', {
      'enabled': enabled,
      if (account != null) 'account': {'name': account, 'enabled': accountEnabled ?? enabled},
    });
  }

  /// 延时 / 签到时段。
  Future<void> setTiming({required int delaySeconds, required bool windowEnabled, String? start, String? end}) async {
    await _post('/api/settings', {
      'delaySeconds': delaySeconds,
      'window': {
        'enabled': windowEnabled,
        if (start != null) 'start': start,
        if (end != null) 'end': end,
      },
    });
  }

  /// 切换云端模式：auto=自动检测；qr=扫码同步；off=关闭。
  Future<void> setMode(String mode) async {
    await _post('/api/settings', {'mode': mode});
  }

  /// 把现场扫到的二维码原文交给云端，让所有账号换 ticket 并签到。
  Future<List<Map<String, dynamic>>> submitQr(String qrContent) async {
    final data = await _post('/api/qr', {'qrContent': qrContent});
    final raw = data['results'];
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  /// 上传整份签到时间表（覆盖）。
  Future<void> setTasks(List<Map<String, dynamic>> tasks) async {
    await _post('/api/settings', {'tasks': tasks});
  }

  /// 一次提交整份云端设置（“保存”按钮）：模式、账号开关、延时、时段、时间表。
  Future<void> saveSettings({
    required String mode,
    required Map<String, bool> accounts,
    required int delaySeconds,
    required bool windowEnabled,
    required String start,
    required String end,
    required List<Map<String, dynamic>> tasks,
  }) async {
    await _post('/api/settings', {
      'mode': mode,
      'accounts': accounts,
      'delaySeconds': delaySeconds,
      'window': {'enabled': windowEnabled, 'start': start, 'end': end},
      'tasks': tasks,
    });
  }

  /// 把 App 的 AI 配置同步给云端答题（不改云端答题开关）。
  Future<void> syncAnswerAi({
    required String endpoint,
    required String model,
    required String apiKey,
  }) async {
    await _post('/api/answer/config', {
      'endpoint': endpoint,
      'model': model,
      if (apiKey.isNotEmpty) 'apiKey': apiKey,
    });
  }

  /// 开关云端答题（实验）。
  Future<void> setAnswerEnabled(bool enabled) async {
    await _post('/api/answer/config', {'enabled': enabled});
  }

  /// 清空服务端的事件记录。
  Future<void> clearEvents() => _post('/api/events/clear', {});

  /// 删除某个账号的凭据。
  Future<void> removeAccount(String name) => _post('/api/remove', {'name': name});

  /// 上传账号凭据。
  Future<int> register({
    required String name,
    required String cookie,
    String? domain,
    String? uid,
  }) async {
    final data = await _post('/api/register', {
      'accounts': [
        {
          'name': name,
          'cookie': cookie,
          if (domain != null) 'domain': domain,
          if (uid != null) 'uid': uid,
        },
      ],
    });
    return data['count'] is num ? (data['count'] as num).toInt() : 0;
  }
}

class CloudCheckItem {
  CloudCheckItem({required this.name, required this.ok, required this.detail, required this.ms});

  final String name;
  final bool ok;
  final String detail;
  final int ms;
}
