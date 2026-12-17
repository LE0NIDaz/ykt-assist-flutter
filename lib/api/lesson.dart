import '../core/errors.dart';
import '../core/http.dart';
import '../models/location.dart';

class CheckinResult {
  CheckinResult({required this.lessonId, required this.bearer, required this.lessonToken});

  final String lessonId;
  final String bearer;
  final String lessonToken;
}

/// A13：签到入课，拿到 HTTP Bearer 与 WebSocket lessonToken。
Future<CheckinResult> checkinLesson(
  RainHttp http, {
  required String uid,
  required String lessonId,
  String? ticket,
}) async {
  Map<String, dynamic> bodyFor(int source) => {
        'source': source,
        'lessonId': lessonId,
        'joinIfNotIn': true,
        if (ticket != null && ticket.isNotEmpty) 'ticket': ticket,
      };

  // 正常课堂用 source 21（签到来源显示正常：APP/扫二维码）。
  var result = await http.json(
    '/api/v3/lesson/checkin',
    method: 'POST',
    uid: uid,
    body: bodyFor(21),
  );
  // 动态二维码课堂没带 ticket 会被 50070 拒掉：退回 source 91 免扫码入课。
  // 91 没有来源名称，签到记录里会显示成「时间 /」。
  if (result.code == 50070 && (ticket == null || ticket.isEmpty)) {
    result = await http.json(
      '/api/v3/lesson/checkin',
      method: 'POST',
      uid: uid,
      body: bodyFor(91),
    );
  }
  if (result.code == 50070) {
    throw RainException('这次课堂需要先扫描动态二维码', code: 50070);
  }
  if (!result.ok) {
    throw RainException(result.message ?? '入课失败（code ${result.code}）', code: result.code);
  }
  final data = result.dataMap;
  final token = (data['lessonToken'] ?? '').toString();
  final bearer = result.headers['set-auth']?.first ?? '';
  if (bearer.isEmpty || token.isEmpty) {
    throw RainException('入课响应缺少课堂凭证');
  }
  return CheckinResult(lessonId: lessonId, bearer: bearer, lessonToken: token);
}

/// A14：解析动态签到二维码，返回 lessonId。
Future<String> resolveDynamicQr(RainHttp http, {required String uid, required String url}) async {
  final result = await http.json('/api/v3/app/scan', method: 'POST', uid: uid, body: {'url': url});
  if (!result.ok) {
    if (result.code == 51203) {
      throw RainException('二维码已过期，请重新扫描', code: 51203);
    }
    throw RainException(result.message ?? '二维码解析失败（code ${result.code}）', code: result.code);
  }
  final value = (result.dataMap['value'] ?? '').toString();
  if (!isValidLessonId(value)) {
    throw RainException('二维码没有返回有效的课堂 ID');
  }
  return value;
}

/// 用「二维码原文」换一次性 ticket（官方 App 的扫码校验通道）。
///
/// 动态二维码签到升级后，checkin 必须带 ticket；ticket 由本接口用
/// qrContent + qrTime 换取，服务端会校验二维码的签名与时效。
Future<String> verifyQrTicket(
  RainHttp http, {
  required String uid,
  required String qrContent,
  int? qrTimeMs,
}) async {
  final result = await http.json(
    '/api/v3/app/qr-code/verify',
    method: 'POST',
    uid: uid,
    extraHeaders: {'X-App-Flow': 'v3'},
    body: {
      'qrContent': qrContent,
      'qrTime': qrTimeMs ?? DateTime.now().millisecondsSinceEpoch,
    },
  );
  if (!result.ok) {
    throw RainException(
      result.message ?? '二维码校验失败（code ${result.code}）',
      code: result.code,
    );
  }
  final data = result.dataMap;
  // 服务端可能直接返回 ticket，也可能包一层 ScanBean。
  var ticket = (data['ticket'] ?? '').toString();
  if (ticket.isEmpty) {
    final bean = data['ScanBean'] ?? data['scanBean'] ?? data['scan'];
    if (bean is Map) {
      ticket = (bean['ticket'] ?? '').toString();
    }
  }
  if (ticket.isEmpty) {
    throw RainException('二维码校验没有返回 ticket：${data.toString()}', code: result.code);
  }
  return ticket;
}

/// A15：查询位置签到状态。
Future<LocationState> fetchLocationState(
  RainHttp http, {
  required String uid,
  required String bearer,
}) async {
  final result = await http.json(
    '/api/v3/lesson/location-checkin/eligibility',
    uid: uid,
    bearer: bearer,
  );
  if (result.code == 401 || result.code == 403) {
    throw RainException('课堂凭证已失效，请重新入课', code: result.code, httpStatus: 403);
  }
  if (!result.ok) {
    throw RainException(result.message ?? '位置签到状态查询失败（code ${result.code}）', code: result.code);
  }
  // 该接口字段按顶层描述，也可能被 data 包一层。
  final raw = result.data is Map ? Map<String, dynamic>.from(result.data as Map) : <String, dynamic>{};
  final normalized = raw.containsKey('data') ? raw : {'data': raw, 'code': result.code};
  final parsed = LocationState.fromJson(normalized);
  if (parsed == null) throw RainException('位置签到状态为空');
  return parsed;
}

/// A16：提交位置签到。
Future<void> submitLocationCheckin(
  RainHttp http, {
  required String uid,
  required String bearer,
  required String lessonId,
  required double lat,
  required double lng,
  String address = '',
}) async {
  if (!isFiniteCoordinate(lat, lng)) {
    throw RainException('坐标不合法');
  }
  final result = await http.json(
    '/api/v3/lesson/location-checkin/submit',
    method: 'POST',
    uid: uid,
    bearer: bearer,
    body: {
      'lat': lat,
      'lng': lng,
      'lessonId': lessonId,
      'source': 54,
      'address': address,
    },
  );
  if (!result.ok) {
    throw RainException(result.message ?? '位置签到提交失败（code ${result.code}）', code: result.code);
  }
}

/// 课堂 ID 校验：只允许数字，不做长度上限的死限制。
///
/// 原版文档写的是 1~10 位，但长江雨课堂的 lessonId 有 11 位以上，
/// 用 10 位上限会把服务端返回的真实课堂 ID 误判成非法。
bool isValidLessonId(String value) {
  final text = value.trim();
  if (!RegExp(r'^\d{1,20}$').hasMatch(text)) return false;
  final parsed = BigInt.tryParse(text);
  return parsed != null && parsed != BigInt.zero;
}
