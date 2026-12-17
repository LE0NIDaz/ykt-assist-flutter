import 'package:dio/dio.dart';

import '../core/cookies.dart';
import '../core/errors.dart';
import '../core/http.dart';
import '../models/user.dart';

/// A04：取用户资料。返回 null 表示会话未通过验证。
Future<RainUser?> fetchProfile(RainHttp http) async {
  final result = await http.json('/v/course_meta/user_info');
  if (!result.ok) {
    throw RainException(result.message ?? '账号资料获取失败（code ${result.code}）', code: result.code);
  }
  final data = result.dataMap;
  final profile = data['user_profile'];
  if (profile is! Map) return null;
  return RainUser.fromProfile(Map<String, dynamic>.from(profile), http.server);
}

/// A04 的「重试三次」版本，供扫码授权成功后使用。
Future<RainUser> fetchProfileWithRetry(RainHttp http, {int attempts = 3}) async {
  Object? lastError;
  for (var i = 0; i < attempts; i++) {
    try {
      final user = await fetchProfile(http);
      if (user != null) return user;
      lastError = RainException('账号资料为空');
    } catch (e) {
      lastError = e;
    }
    await Future<void>.delayed(Duration(milliseconds: 400 * (i + 1)));
  }
  throw lastError is Exception ? lastError : RainException('$lastError');
}

/// A05：获取登录二维码。
class LoginQr {
  LoginQr({required this.token, this.imageUrl, this.content});

  final String token;
  final String? imageUrl;
  final String? content;
}

Future<LoginQr> fetchLoginQr(RainHttp http, {CancelToken? cancelToken}) async {
  final result = await http.jsonOk('/api/v3/user/login/pre-info', cancelToken: cancelToken);
  final data = result.dataMap;
  final token = (data['token'] ?? '').toString();
  if (token.isEmpty) throw RainException('未取得二维码登录 token');
  return LoginQr(
    token: token,
    imageUrl: data['qrImage']?.toString(),
    content: data['qrContent']?.toString(),
  );
}

/// A06：长轮询等待扫码授权。返回 true 表示授权成功。
/// 50001 表示等待超时（需要换码），其他非 0 视为失败。
Future<void> waitForQrLogin(RainHttp http, String token, {CancelToken? cancelToken}) async {
  final result = await http.json(
    '/api/v3/user/login',
    method: 'POST',
    body: {'token': token},
    receiveTimeoutSeconds: 31,
    cancelToken: cancelToken,
  );
  if (result.code == 0) return;
  if (result.code == 50001) {
    throw RainException('二维码等待超时，请重新获取', code: 50001);
  }
  throw RainException(result.message ?? '扫码登录失败（code ${result.code}）', code: result.code);
}

/// 账号密码 / 短信登录（A03）。
Future<void> loginWithCredentials(
  RainHttp http, {
  required int type,
  String phoneNumber = '',
  String password = '',
  String email = '',
  String code = '',
  String pushDeviceId = '',
  String ticket = '',
  String rand = '',
}) async {
  final result = await http.json(
    '/api/v3/user/login/app',
    method: 'POST',
    body: {
      'type': type,
      'phoneNumber': phoneNumber,
      'password': password,
      'email': email,
      'code': code,
      'pushDeviceId': pushDeviceId,
      'ticket': ticket,
      'rand': rand,
    },
  );
  if (result.code != 0) {
    throw RainException(result.message ?? '登录失败（code ${result.code}）', code: result.code);
  }
}

/// A01：发送短信验证码。
Future<void> sendSmsCode(
  RainHttp http, {
  required String phoneNumber,
  required String ticket,
  required String rand,
}) async {
  final result = await http.json(
    '/api/v3/user/code/send',
    method: 'POST',
    body: {'phoneNumber': phoneNumber, 'email': '', 'ticket': ticket, 'rand': rand},
  );
  if (result.code != 0) {
    throw RainException(result.message ?? '验证码发送失败（code ${result.code}）', code: result.code);
  }
}

/// A02：校验短信验证码。
Future<void> verifySmsCode(
  RainHttp http, {
  required String phoneNumber,
  required String code,
}) async {
  final result = await http.json(
    '/api/v3/user/code/verify',
    method: 'POST',
    body: {'phoneNumber': phoneNumber, 'email': '', 'code': code},
  );
  if (result.code != 0) {
    throw RainException(result.message ?? '验证码校验失败（code ${result.code}）', code: result.code);
  }
}

/// Cookie 登录：粘贴 Cookie 后校验，成功返回账号资料。
Future<RainUser> loginWithCookies(
  RainHttp http, {
  required String pastedCookies,
}) async {
  final values = CookieStore.parsePasted(pastedCookies, host: http.server.host);
  http.cookies.putHost(http.server.host, values);
  final user = await fetchProfileWithRetry(http, attempts: 2);
  return user;
}
