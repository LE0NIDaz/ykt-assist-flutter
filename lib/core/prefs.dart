import 'dart:io';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// 全局轻量存储。所有持久化偏好都走这里，键名集中在此文件便于审查。
class Prefs {
  static late SharedPreferences _p;

  static Future<void> init() async {
    _p = await SharedPreferences.getInstance();
  }

  static String? getString(String key) => _p.getString(key);
  static int? getInt(String key) => _p.getInt(key);
  static bool? getBool(String key) => _p.getBool(key);
  static double? getDouble(String key) => _p.getDouble(key);
  static List<String>? getStringList(String key) => _p.getStringList(key);

  static Future<void> setString(String key, String value) => _p.setString(key, value);
  static Future<void> setInt(String key, int value) => _p.setInt(key, value);
  static Future<void> setBool(String key, bool value) => _p.setBool(key, value);
  static Future<void> setDouble(String key, double value) => _p.setDouble(key, value);
  static Future<void> setStringList(String key, List<String> value) =>
      _p.setStringList(key, value);

  static Future<void> remove(String key) => _p.remove(key);
  static Set<String> get keys => _p.getKeys();
}

/// 当前设备信息，用于构造雨课堂需要的请求头与默认 User-Agent。
class DeviceInfo {
  DeviceInfo._();

  static String get osName => Platform.isIOS ? 'iOS' : (Platform.isAndroid ? 'Android' : 'other');

  static String get osVersion {
    final raw = Platform.operatingSystemVersion;
    final match = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(raw);
    final version = match?.group(1) ?? '17.0';
    if (Platform.isIOS) return version;
    return '16';
  }

  static String get model {
    if (Platform.isIOS) return 'iPhone';
    return Platform.localHostname.isEmpty ? 'Android Device' : 'Android Device';
  }

  /// 雨课堂客户端里常见的 UA 模板；设置页可覆盖。
  static String get defaultUserAgent {    if (Platform.isIOS) {
      return 'Mozilla/5.0 (iPhone; CPU iPhone OS $osVersion like Mac OS X) '
          'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/$osVersion '
          'Mobile/15E148 Safari/604.1 flutterApp Mobile flutterApp';
    }
    return 'Mozilla/5.0 (Linux; Android $osVersion; $model Build/unknown; wv) '
        'AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 '
        'Chrome/153.0.8010.36 Mobile Safari/537.36 flutterApp Mobile flutterApp';
  }

  static const _pushIdKey = 'push_device_id';

  /// 登录接口的 pushDeviceId：本机随机标识，不读硬件信息。
  ///
  /// 用标准 UUID v4（36 位带横线）——原版 Android 客户端就是
  /// `UUID.randomUUID().toString()`，服务端对格式可能挑剔。
  static String get pushDeviceId {
    final existing = Prefs.getString(_pushIdKey);
    if (existing != null && existing.length == 36) return existing;
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant
    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final id = '${bytes.sublist(0, 4).map(hex).join()}-'
        '${bytes.sublist(4, 6).map(hex).join()}-'
        '${bytes.sublist(6, 8).map(hex).join()}-'
        '${bytes.sublist(8, 10).map(hex).join()}-'
        '${bytes.sublist(10, 16).map(hex).join()}';
    Prefs.setString(_pushIdKey, id);
    return id;
  }
}
