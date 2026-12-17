import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'log.dart';
import 'prefs.dart';

/// Keychain（iOS）/ Keystore（Android）薄封装。
///
/// 任何一步失败都不抛异常：返回 null / 写入失败时由调用方回退到 SharedPreferences，
/// 保证"最坏情况下功能还能用，只是没加密"。
class SecureStore {
  SecureStore._();

  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
      synchronizable: false,
    ),
    aOptions: AndroidOptions(),
  );

  static bool _available = true;
  static bool _checked = false;

  /// 上一次读写是否成功；自检页用它显示当前存储方式。
  static bool get available => _available;

  static Future<String?> read(String key) async {
    try {
      final value = await _storage.read(key: key);
      _available = true;
      _checked = true;
      return value;
    } catch (e) {
      _available = false;
      _checked = true;
      Log.w('安全存储读取失败（$key）：$e');
      return null;
    }
  }

  static Future<bool> write(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
      _available = true;
      _checked = true;
      return true;
    } catch (e) {
      _available = false;
      _checked = true;
      Log.w('安全存储写入失败（$key）：$e');
      return false;
    }
  }

  static Future<void> delete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (e) {
      Log.w('安全存储删除失败（$key）：$e');
    }
  }

  static String describe() {
    if (!_checked) return '尚未使用';
    return _available ? 'Keychain / Keystore（加密）' : 'SharedPreferences（明文，加密不可用）';
  }

  /// 启动时做一次探测，让自检页和日志能提前反映真实状态。
  static Future<void> probe() async {
    const key = 'secure.probe';
    final ok = await write(key, '1');
    if (ok) await delete(key);
    Log.i('凭证存储：${ok ? 'Keychain / Keystore 可用' : '退化为 SharedPreferences 明文'}');
  }

  /// 一次性迁移：把旧的明文值搬到安全存储并清掉明文。
  static Future<String?> readWithMigration({
    required String secureKey,
    required String legacyPrefsKey,
  }) async {
    final secured = await read(secureKey);
    if (secured != null && secured.isNotEmpty) return secured;
    final legacy = Prefs.getString(legacyPrefsKey);
    if (legacy == null || legacy.isEmpty) return null;
    final moved = await write(secureKey, legacy);
    if (moved) {
      await Prefs.remove(legacyPrefsKey);
      Log.i('已把 $legacyPrefsKey 迁移到加密存储');
    }
    return legacy;
  }

  static Future<void> writeWithFallback({
    required String secureKey,
    required String legacyPrefsKey,
    required String value,
  }) async {
    final ok = await write(secureKey, value);
    if (!ok) {
      // 加密不可用时退回明文，至少功能不中断。
      await Prefs.setString(legacyPrefsKey, value);
    } else if (Prefs.getString(legacyPrefsKey) != null) {
      await Prefs.remove(legacyPrefsKey);
    }
  }

  static Future<void> deleteBoth({
    required String secureKey,
    required String legacyPrefsKey,
  }) async {
    await delete(secureKey);
    await Prefs.remove(legacyPrefsKey);
  }
}
