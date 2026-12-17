import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../core/errors.dart';
import '../core/http.dart';
import '../models/presentation.dart';
import '../models/quiz.dart';

/// A17：实时课堂整份课件。
Future<Presentation> fetchLivePresentation(
  RainHttp http, {
  required String uid,
  required String bearer,
  required String presentationId,
}) async {
  final result = await http.json(
    '/api/v3/lesson/presentation/fetch',
    uid: uid,
    bearer: bearer,
    query: {'presentation_id': presentationId},
  );
  if (!result.ok) {
    throw RainException(result.message ?? '课件获取失败（code ${result.code}）', code: result.code);
  }
  final data = result.dataMap;
  final presentation = Presentation.fromJson(
    data.containsKey('data') ? Map<String, dynamic>.from(data['data'] as Map) : data,
    presentationId: presentationId,
  );
  if (presentation.isEmpty) throw RainException('课件没有可显示的页面');
  return presentation;
}

/// A20 + A21：上传主观题答案图片，返回可直接写入 result.pics 的地址。
Future<AnswerImage> uploadAnswerImage(
  RainHttp http, {
  required String uid,
  required Uint8List bytes,
  required String fileName,
  String contentType = 'image/jpeg',
}) async {
  final tokenResult = await http.json(
    '/pc/generate_qiniu_token',
    method: 'POST',
    uid: uid,
    body: {'bucket_name': 'cms-attachment', 'expired_time': 3600},
  );
  if (!(tokenResult.dataMap['success'] == true)) {
    throw RainException(tokenResult.message ?? '未取得图片上传凭证');
  }
  final payload = tokenResult.dataMap;
  final nested = payload['data'] is Map ? Map<String, dynamic>.from(payload['data'] as Map) : const <String, dynamic>{};
  final token = (payload['token'] ?? nested['token'] ?? '').toString();
  if (token.isEmpty) throw RainException('图片上传凭证为空');

  final key = '${DateTime.now().millisecondsSinceEpoch}$fileName';
  final form = FormData.fromMap({
    'token': token,
    'key': key,
    'fname': fileName,
    'file': MultipartFile.fromBytes(bytes, filename: fileName, contentType: DioMediaType.parse(contentType)),
  });

  final upload = await http.uploadMultipart('https://upload.qiniup.com/', form);
  final body = upload.data;
  final map = body is Map ? Map<String, dynamic>.from(body) : <String, dynamic>{};
  final success = map['success'] == true || map['key'] != null;
  final returnedKey = (map['key'] ?? key).toString();
  if (!success || returnedKey.isEmpty) {
    throw RainException(map['error']?.toString() ?? '图片上传失败');
  }
  final pic = 'https://qn-scd1.yuketang.cn/$returnedKey';
  return AnswerImage(picUrl: pic, thumbUrl: '$pic?imageView2/2/w/568');
}
