import 'dart:convert';

import '../core/secure_store.dart';
import '../core/servers.dart';
import '../models/credential.dart';

/// 课堂凭证仓储。按「服务器 / 账号 / 课堂」三层隔离，长期保存。
///
/// 数据放在 Keychain（iOS）/ Keystore（Android）；加密不可用时自动退回明文，
/// 旧版本的明文记录会在首次读取时迁移过去。
class CredentialStore {
  CredentialStore._();

  static String _key(RainServer server, String uid) => 'credentials:${server.storageKey}/$uid';

  static Future<String?> _read(RainServer server, String uid) {
    final key = _key(server, uid);
    return SecureStore.readWithMigration(secureKey: key, legacyPrefsKey: key);
  }

  static Future<void> _write(RainServer server, String uid, String value) {
    final key = _key(server, uid);
    return SecureStore.writeWithFallback(
      secureKey: key,
      legacyPrefsKey: key,
      value: value,
    );
  }

  static Future<List<ClassroomCredential>> allFor(RainServer server, String uid) async {
    final raw = await _read(server, uid);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      final result = <ClassroomCredential>[];
      decoded.forEach((lessonId, value) {
        if (value is Map) {
          final parsed = ClassroomCredential.fromJson(
            Map<String, dynamic>.from(value),
            server: server,
            uid: uid,
          );
          if (parsed != null) result.add(parsed);
        }
      });
      result.sort((a, b) => (b.savedAt ?? 0).compareTo(a.savedAt ?? 0));
      return result;
    } catch (_) {
      return const [];
    }
  }

  static Future<ClassroomCredential?> get(RainServer server, String uid, String lessonId) async {
    final list = await allFor(server, uid);
    for (final item in list) {
      if (item.lessonId == lessonId) return item;
    }
    return null;
  }

  static Future<void> save(ClassroomCredential credential) async {
    final existing = <String, dynamic>{};
    final raw = await _read(credential.server, credential.uid);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) => existing[k.toString()] = v);
        }
      } catch (_) {}
    }
    existing[credential.lessonId] = credential.toJson();
    await _write(credential.server, credential.uid, jsonEncode(existing));
  }

  static Future<void> remove(RainServer server, String uid, String lessonId) async {
    final raw = await _read(server, uid);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.remove(lessonId);
        await _write(server, uid, jsonEncode(decoded));
      }
    } catch (_) {}
  }

  static Future<void> clearFor(RainServer server, String uid) async {
    final key = _key(server, uid);
    await SecureStore.deleteBoth(secureKey: key, legacyPrefsKey: key);
  }
}
