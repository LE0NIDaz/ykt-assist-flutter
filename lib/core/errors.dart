/// 业务错误。雨课堂有 HTTP 2xx 但业务 code 非 0 的情况，两者分开表达。
class RainException implements Exception {
  RainException(this.message, {this.code, this.httpStatus});

  final String message;
  final int? code;
  final int? httpStatus;

  bool get isAuthError => httpStatus == 401 || httpStatus == 403 || code == 50070;

  @override
  String toString() => message;
}

/// 网络层错误（超时、断网、DNS）。
class RainNetworkException extends RainException {
  RainNetworkException(super.message);
}

/// 统一解析 `{code, msg, data}` 外壳，成功返回 data。
class ApiResult {
  ApiResult(this.code, this.message, this.data, this.headers);

  final int? code;
  final String? message;
  final dynamic data;
  final Map<String, List<String>> headers;

  bool get ok => code == null || code == 0;

  Map<String, dynamic> get dataMap =>
      data is Map ? Map<String, dynamic>.from(data as Map) : <String, dynamic>{};

  List<dynamic> get dataList => data is List ? data as List : const [];
}

/// 把秒级或毫秒级时间戳统一成毫秒，服务端两者都出现过。
int? normalizeEpochMs(dynamic value) {
  if (value == null) return null;
  int? raw;
  if (value is int) {
    raw = value;
  } else if (value is num) {
    raw = value.toInt();
  } else if (value is String) {
    raw = int.tryParse(value.trim());
  }
  if (raw == null || raw <= 0) return null;
  // 10 位视为秒。
  if (raw < 100000000000) return raw * 1000;
  return raw;
}

String? asStringOrNull(dynamic value) {
  if (value == null) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}

double? asFiniteDouble(dynamic value) {
  double? parsed;
  if (value is num) {
    parsed = value.toDouble();
  } else if (value is String) {
    parsed = double.tryParse(value.trim());
  }
  if (parsed == null || parsed.isNaN || parsed.isInfinite) return null;
  return parsed;
}
