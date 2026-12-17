import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'cookies.dart';
import 'errors.dart';
import 'log.dart';
import 'prefs.dart';
import 'servers.dart';
import 'session_bus.dart';

/// 设置页可覆盖的 User-Agent / 设备头。
class RainHeaders {
  static const _uaKey = 'settings.user_agent';

  /// 默认 UA 用「Android」，和雨课堂 Android 客户端 / 参考实现逐字一致。
  static String get userAgent {
    final custom = Prefs.getString(_uaKey);
    if (custom != null && custom.trim().isNotEmpty) return custom.trim();
    return 'Android';
  }

  static Future<void> setUserAgent(String? value) async {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      await Prefs.remove(_uaKey);
    } else {
      await Prefs.setString(_uaKey, trimmed);
    }
  }

  /// 校验自定义 UA：只允许可打印 ASCII，长度不超过 2048。
  static String? validate(String value) {
    final text = value.trim();
    if (text.isEmpty) return 'User-Agent 不能为空';
    if (text.length > 2048) return 'User-Agent 过长（最多 2048 字符）';
    for (final code in text.codeUnits) {
      if (code < 0x20 || code > 0x7e) return 'User-Agent 只能包含可打印 ASCII 字符';
    }
    return null;
  }

  static Map<String, String> base(RainServer server) {
    return {
      'user-agent': userAgent,
      'brand': 'google Pixel 9 Pro',
      'uuid': '',
      'buildnumber': '1610',
      'xtua': 'client=app&tag=1.3.7&platform=Android',
      'systemversion': '16',
      'incremental': '14624737',
      'accept': 'application/json',
      'isphysicaldevice': 'true',
      'xtbz': 'ykt',
      'x-client': 'app',
      // 和 course_helper 1.3.7 对齐：新版校验链要求 app-flow 与 version
      'x-app-flow': 'v3',
      'version': '1.3.7',
    };
  }
}

/// 一个会话 = 一份 Cookie + 一个服务。课堂 Bearer 由调用方按请求传入。
class RainHttp {
  RainHttp({required this.server, required this.cookies});

  final RainServer server;
  final CookieStore cookies;

  static final Map<String, RainHttp> _cache = {};

  /// 临时会话（登录流程、Cookie 校验），不落盘。
  static RainHttp temporary(RainServer server) =>
      RainHttp(server: server, cookies: CookieStore(serverKey: server.host));

  /// 已登录账号的会话，Cookie 从磁盘恢复并自动写回。
  static Future<RainHttp> forUser(RainServer server, String uid) async {
    final key = '${server.host}/$uid';
    final cached = _cache[key];
    if (cached != null) return cached;
    final store = await CookieStore.persistent(server.host, uid);
    final http = RainHttp(server: server, cookies: store);
    _cache[key] = http;
    return http;
  }

  static Future<void> forget(RainServer server, String uid) async {
    _cache.remove('${server.host}/$uid');
    await CookieStore.clear(server.host, uid);
  }

  late final Dio _dio = _buildDio();

  Dio _buildDio() {
    final dio = Dio(BaseOptions(
      baseUrl: server.baseUrl,
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 20),
      followRedirects: false,
      // 业务错误通过 body 的 code 判断；5xx 也读出来，好把服务端 msg 显示给用户。
      validateStatus: (status) => status != null && status >= 200 && status < 600,
    ));
    dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) {
        options.extra['logStart'] = DateTime.now().millisecondsSinceEpoch;
        final headers = RainHeaders.base(server);
        headers.forEach((key, value) {
          options.headers.putIfAbsent(key, () => value);
        });
        final cookieHeader = cookies.headerFor(options.uri);
        if (cookieHeader.isNotEmpty) {
          options.headers['cookie'] = cookieHeader;
        }
        // 不额外塞 x-csrftoken / sessionid 头：会话由 Cookie 头携带，
        // 多出来的头会被服务端当成异常请求（参考实现也是这么做的）。
        handler.next(options);
      },
      onResponse: (response, handler) {
        final raw = response.headers['set-cookie'];
        if (raw != null && raw.isNotEmpty) {
          cookies.absorb(raw, response.requestOptions.uri);
          cookies.persist();
        }
        _logExchange(response.requestOptions, response: response);
        handler.next(response);
      },
      onError: (error, handler) {
        _logExchange(error.requestOptions, error: error);
        handler.next(error);
      },
    ));
    return dio;
  }

  Future<ApiResult> json(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? query,
    Object? body,
    String? bearer,
    String? uid,
    Map<String, String>? extraHeaders,
    int? receiveTimeoutSeconds,
    CancelToken? cancelToken,
  }) async {
    final headers = <String, String>{...?extraHeaders};
    if (bearer != null && bearer.isNotEmpty) {
      headers['authorization'] = 'Bearer $bearer';
    }
    if (uid != null && uid.isNotEmpty) {
      // 只带 x-uid，sessionid 交给 Cookie 头，避免服务端把重复的会话头当异常请求。
      headers['x-uid'] = uid;
    }
    Response<dynamic> response;
    try {
      response = await _dio.request<dynamic>(
        path,
        data: body,
        queryParameters: query,
        cancelToken: cancelToken,
        options: Options(
          method: method,
          headers: headers,
          contentType: body == null ? null : Headers.jsonContentType,
          receiveTimeout:
              receiveTimeoutSeconds == null ? null : Duration(seconds: receiveTimeoutSeconds),
        ),
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel || (cancelToken?.isCancelled ?? false)) {
        throw RainException('请求已取消', code: -2);
      }
      throw RainNetworkException(_describe(e));
    } catch (e) {
      // 取消时底层可能抛 HttpException（Bad file descriptor）而不是 DioException。
      if (cancelToken?.isCancelled ?? false) {
        throw RainException('请求已取消', code: -2);
      }
      throw RainNetworkException('请求失败：$e');
    }

    final status = response.statusCode ?? 0;
    var payload = response.data;
    if (payload is String) {
      final text = payload.trim();
      if (text.isEmpty) payload = null;
      try {
        payload = jsonDecode(text);
      } catch (_) {
        payload = null;
      }
    }

    if (payload is! Map) {
      if (status == 401 || status == 403) {
        SessionBus.markExpired();
        throw RainException('登录状态失效，请重新登录', httpStatus: status);
      }
      final snippet = _bodySnippet(response.data);
      throw RainException(
        snippet == null
            ? '服务器返回了无法识别的内容（HTTP $status）'
            : '服务器错误（HTTP $status）：$snippet',
        httpStatus: status,
      );
    }

    final map = Map<String, dynamic>.from(payload);
    final codeRaw = map['code'];
    final code = codeRaw is num ? codeRaw.toInt() : int.tryParse('${codeRaw ?? ''}');
    final message = map['msg']?.toString();
    final result = ApiResult(code, message, map.containsKey('data') ? map['data'] : map, response.headers.map);

    if (status == 401 || status == 403) {
      SessionBus.markExpired();
      throw RainException(message ?? '登录状态失效，请重新登录', code: code, httpStatus: status);
    }
    if (status >= 500) {
      throw RainException(
        message ?? _bodySnippet(map) ?? '服务器错误（HTTP $status）',
        code: code,
        httpStatus: status,
      );
    }
    return result;
  }

  /// 请求并把非 0 业务码直接抛异常，适合调用方只关心成功的接口。
  Future<ApiResult> jsonOk(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? query,
    Object? body,
    String? bearer,
    String? uid,
    Map<String, String>? extraHeaders,
    int? receiveTimeoutSeconds,
    CancelToken? cancelToken,
  }) async {
    final result = await json(
      path,
      method: method,
      query: query,
      body: body,
      bearer: bearer,
      uid: uid,
      extraHeaders: extraHeaders,
      receiveTimeoutSeconds: receiveTimeoutSeconds,
      cancelToken: cancelToken,
    );
    if (!result.ok) {
      throw RainException(
        result.message ?? '请求失败（code ${result.code}）',
        code: result.code,
      );
    }
    return result;
  }

  /// 上传到绝对地址（七牛）。外部域名不会带上雨课堂 Cookie。
  Future<ApiResult> uploadMultipart(
    String url,
    FormData form, {
    Map<String, String>? headers,
  }) async {
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: form,
        options: Options(
          headers: headers,
          // 不要手动指定 content-type，交给 FormData 生成带 boundary 的头。
          receiveTimeout: const Duration(seconds: 60),
          followRedirects: true,
        ),
      );
      var payload = response.data;
      if (payload is String) {
        try {
          payload = jsonDecode(payload);
        } catch (_) {
          payload = null;
        }
      }
      final map = payload is Map ? Map<String, dynamic>.from(payload) : <String, dynamic>{};
      final codeRaw = map['code'];
      final code = codeRaw is num ? codeRaw.toInt() : int.tryParse('${codeRaw ?? ''}');
      return ApiResult(code, map['error']?.toString() ?? map['msg']?.toString(), map, response.headers.map);
    } on DioException catch (e) {
      throw RainNetworkException(_describe(e));
    }
  }

  /// 拉取图片 / 任意二进制资源（二维码、课件页、七牛图片）。
  Future<Uint8List> bytes(String url, {int? receiveTimeoutSeconds}) async {
    try {
      final response = await _dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: Duration(seconds: receiveTimeoutSeconds ?? 30),
          headers: {'accept': 'image/*,*/*'},
          // 图片 CDN 常用 302 跳转，这里跟随。
          followRedirects: true,
        ),
      );
      final data = response.data;
      if (data == null) throw RainException('图片为空');
      return Uint8List.fromList(data);
    } on DioException catch (e) {
      throw RainNetworkException(_describe(e));
    }
  }

  /// 只记录路径、状态码、业务码与耗时；4xx/5xx 额外记一小段响应体，便于定位。
  /// 任何情况下都不写 Cookie、请求头、请求体或令牌。
  static void _logExchange(
    RequestOptions options, {
    Response<dynamic>? response,
    DioException? error,
  }) {
    final start = options.extra['logStart'];
    final elapsed = start is int ? DateTime.now().millisecondsSinceEpoch - start : null;
    if (error != null) {
      // 用户/程序主动取消不写日志，避免 30 秒长轮询被换码打断时刷一堆"网络异常"。
      if (error.type == DioExceptionType.cancel) return;
      final body = error.response?.data;
      final detail = _describe(error);
      final snippet = _bodySnippet(body);
      if (error.response != null) {
        Log.recordFailure(
          method: options.method,
          path: options.uri.path,
          status: error.response?.statusCode,
          body: _rawBody(body),
        );
      }
      Log.net(
        options.method,
        options.uri.path,
        status: error.response?.statusCode,
        elapsedMs: elapsed,
        message: snippet == null ? detail : '$detail | $snippet',
      );
      return;
    }
    int? code;
    String? message;
    final data = response?.data;
    if (data is Map) {
      final rawCode = data['code'];
      if (rawCode is num) {
        code = rawCode.toInt();
      } else if (rawCode != null) {
        code = int.tryParse('$rawCode');
      }
      message = data['msg']?.toString();
    }
    final status = response?.statusCode ?? 0;
    if (status >= 400 && (message == null || message.isEmpty)) {
      final snippet = _bodySnippet(data);
      if (snippet != null) message = snippet;
    }
    if (status >= 400 || (code != null && code != 0)) {
      Log.recordFailure(
        method: options.method,
        path: options.uri.path,
        status: response?.statusCode,
        code: code,
        body: _rawBody(data),
      );
    }
    Log.net(
      options.method,
      options.uri.path,
      status: response?.statusCode,
      code: code,
      message: message,
      elapsedMs: elapsed,
    );
  }

  /// 原始响应体（用于失败记录，尽量保留服务端原话）。
  static String _rawBody(dynamic data) {
    if (data == null) return '';
    if (data is String) return data;
    try {
      return jsonEncode(data);
    } catch (_) {
      return data.toString();
    }
  }

  /// 从 4xx/5xx 的响应体里取一小段可读内容（去标签、压空白、截断）。
  static String? _bodySnippet(dynamic data) {
    String? text;
    if (data is String) {
      text = data;
    } else if (data is Map) {
      final candidate = data['msg'] ?? data['message'] ?? data['error'] ?? data['error_msg'];
      if (candidate != null) {
        text = candidate.toString();
      } else {
        try {
          text = jsonEncode(data);
        } catch (_) {
          text = null;
        }
      }
    }
    if (text == null) return null;
    var flat = text
        .replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (flat.isEmpty) return null;
    if (flat.length > 160) flat = '${flat.substring(0, 160)}…';
    return flat;
  }

  static String _describe(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return '网络超时，请检查网络后重试';
      case DioExceptionType.connectionError:
        return '无法连接服务器，请检查网络';
      case DioExceptionType.badCertificate:
        return '服务器证书校验失败';
      case DioExceptionType.cancel:
        return '请求已取消';
      case DioExceptionType.badResponse:
        return '服务器返回错误（HTTP ${e.response?.statusCode}）';
      case DioExceptionType.unknown:
        return '网络异常：${e.message ?? e.error}';
      case DioExceptionType.transformTimeout:
        return '网络超时，请检查网络后重试';
    }
  }
}
