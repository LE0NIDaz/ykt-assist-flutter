import 'dart:convert';

import 'errors.dart';
import 'secure_store.dart';

class CookieEntry {
  CookieEntry(this.value, this.expiresAt);

  final String value;
  final int? expiresAt;

  bool get expired =>
      expiresAt != null && DateTime.now().millisecondsSinceEpoch > expiresAt!;

  Map<String, dynamic> toJson() => {'v': value, 'e': expiresAt};

  static CookieEntry fromJson(dynamic json) {
    if (json is String) return CookieEntry(json, null);
    if (json is Map) {
      return CookieEntry(
        (json['v'] ?? '').toString(),
        json['e'] is num ? (json['e'] as num).toInt() : null,
      );
    }
    return CookieEntry('', null);
  }
}

/// 每个账号一份 Cookie。临时登录流程用内存实例，验证通过后由调用方提升为持久实例。
class CookieStore {
  CookieStore({this.storageKey, this.serverKey});

  /// 形如 `<serverHost>/<userId>`；为 null 表示只在内存中（临时会话）。
  final String? storageKey;
  final String? serverKey;

  final Map<String, Map<String, CookieEntry>> _byHost = {};

  static Future<CookieStore> persistent(String serverHost, String uid) async {
    final store = CookieStore(storageKey: '$serverHost/$uid', serverKey: serverHost);
    await store.load();
    return store;
  }

  CookieStore memory({String? serverKey})
      => CookieStore(serverKey: serverKey ?? this.serverKey);

  Future<void> load() async {
    if (storageKey == null) return;
    // Cookie 优先从 Keychain / Keystore 读，旧版本明文会自动迁移过来。
    final raw = await SecureStore.readWithMigration(
      secureKey: 'cookies:$storageKey',
      legacyPrefsKey: 'cookies:$storageKey',
    );
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      decoded.forEach((host, cookies) {
        if (cookies is! Map) return;
        final target = <String, CookieEntry>{};
        cookies.forEach((name, entry) {
          final parsed = CookieEntry.fromJson(entry);
          if (!parsed.expired && parsed.value.isNotEmpty) {
            target[name.toString()] = parsed;
          }
        });
        if (target.isNotEmpty) _byHost[host.toString()] = target;
      });
    } catch (_) {
      // 损坏的 Cookie 记录直接忽略，重新登录即可。
    }
  }

  Future<void> persist() async {
    if (storageKey == null) return;
    final payload = <String, dynamic>{};
    _byHost.forEach((host, cookies) {
      if (cookies.isEmpty) return;
      payload[host] = cookies.map((name, entry) => MapEntry(name, entry.toJson()));
    });
    await SecureStore.writeWithFallback(
      secureKey: 'cookies:$storageKey',
      legacyPrefsKey: 'cookies:$storageKey',
      value: jsonEncode(payload),
    );
  }

  static Future<void> clear(String serverHost, String uid) async {
    await SecureStore.deleteBoth(
      secureKey: 'cookies:$serverHost/$uid',
      legacyPrefsKey: 'cookies:$serverHost/$uid',
    );
  }

  /// 吸收响应的 Set-Cookie。dio 把多条 Set-Cookie 放在同名 header 列表里。
  void absorb(List<String> setCookies, Uri requestUri) {
    for (final raw in setCookies) {
      final parsed = _parseSetCookie(raw, requestUri);
      if (parsed == null) continue;
      final host = parsed.host;
      final bucket = _byHost.putIfAbsent(host, () => <String, CookieEntry>{});
      if (parsed.expired) {
        bucket.remove(parsed.name);
        if (bucket.isEmpty) _byHost.remove(host);
      } else {
        bucket[parsed.name] = CookieEntry(parsed.value, parsed.expiresAt);
      }
    }
  }

  String headerFor(Uri uri) {
    final cookies = <String>[];
    final host = uri.host;
    _byHost.forEach((cookieHost, bucket) {
      final matches = host == cookieHost ||
          host.endsWith('.$cookieHost') ||
          cookieHost.endsWith('.$host') ||
          (cookieHost.startsWith('.') && host.endsWith(cookieHost));
      if (!matches) return;
      bucket.forEach((name, entry) {
        if (!entry.expired) cookies.add('$name=${entry.value}');
      });
    });
    return cookies.join('; ');
  }

  /// 把临时会话里的 Cookie 合并进来（登录成功后提升为持久会话用）。
  void absorbAll(CookieStore other) {
    other._byHost.forEach((host, bucket) {
      final target = _byHost.putIfAbsent(host, () => <String, CookieEntry>{});
      target.addAll(bucket);
    });
  }

  String? value(String name) {    for (final bucket in _byHost.values) {
      final entry = bucket[name];
      if (entry != null && !entry.expired) return entry.value;
    }
    return null;
  }

  /// 设置页展示 / 复制用。
  String flatten() {
    final parts = <String>[];
    _byHost.forEach((host, bucket) {
      bucket.forEach((name, entry) {
        if (!entry.expired) parts.add('$name=${entry.value}');
      });
    });
    return parts.join('; ');
  }

  bool get isEmpty => flatten().isEmpty;

  /// 从用户粘贴的文本里解析 `sessionid=...; csrftoken=...` 形式的 Cookie。
  static Map<String, String> parsePasted(String text, {required String host}) {
    var source = text.trim();
    if (source.toLowerCase().startsWith('cookie:')) {
      source = source.substring(7).trim();
    }
    // 拒绝整段 HTTP 报文。
    if (source.contains('\n') || source.contains('\r')) {
      throw RainException('请只粘贴 Cookie 本身，不要包含换行或完整请求头');
    }
    final result = <String, String>{};
    for (final chunk in source.split(';')) {
      final index = chunk.indexOf('=');
      if (index <= 0) continue;
      final name = chunk.substring(0, index).trim();
      final value = chunk.substring(index + 1).trim();
      if (name.isEmpty || value.isEmpty) continue;
      if (!RegExp(r'^[A-Za-z0-9_\-]+$').hasMatch(name)) continue;
      result[name] = value;
    }
    if (result.isEmpty) {
      throw RainException('没有解析到有效的 Cookie 字段');
    }
    return result;
  }

  void putHost(String host, Map<String, String> values) {
    _byHost[host] = values.map((k, v) => MapEntry(k, CookieEntry(v, null)));
  }

  _ParsedCookie? _parseSetCookie(String raw, Uri requestUri) {
    final segments = raw.split(';');
    if (segments.isEmpty) return null;
    final pair = segments.first;
    final index = pair.indexOf('=');
    if (index <= 0) return null;
    final name = pair.substring(0, index).trim();
    final value = pair.substring(index + 1).trim();
    if (name.isEmpty) return null;

    var host = requestUri.host;
    int? expiresAt;
    var deleted = false;
    for (final segment in segments.skip(1)) {
      final trimmed = segment.trim();
      final eq = trimmed.indexOf('=');
      if (eq <= 0) continue;
      final key = trimmed.substring(0, eq).trim().toLowerCase();
      final val = trimmed.substring(eq + 1).trim();
      if (key == 'domain') {
        var domain = val.toLowerCase();
        if (domain.startsWith('.')) domain = domain.substring(1);
        if (domain.isNotEmpty) host = domain;
      } else if (key == 'max-age') {
        final seconds = int.tryParse(val);
        if (seconds != null) {
          if (seconds <= 0) {
            deleted = true;
          } else {
            expiresAt = DateTime.now().millisecondsSinceEpoch + seconds * 1000;
          }
        }
      } else if (key == 'expires') {
        final parsed = _parseHttpDate(val);
        if (parsed != null) {
          if (parsed.isBefore(DateTime.now())) {
            deleted = true;
          } else {
            expiresAt = parsed.millisecondsSinceEpoch;
          }
        }
      }
    }
    return _ParsedCookie(name, value, host, expiresAt, deleted);
  }

  static DateTime? _parseHttpDate(String value) {
    try {
      // 形如 `Wed, 21 Oct 2015 07:28:00 GMT`。
      const months = {
        'Jan': 1, 'Feb': 2, 'Mar': 3, 'Apr': 4, 'May': 5, 'Jun': 6,
        'Jul': 7, 'Aug': 8, 'Sep': 9, 'Oct': 10, 'Nov': 11, 'Dec': 12,
      };
      final match = RegExp(
        r'(\d{1,2})[ \-]([A-Za-z]{3})[ \-](\d{2,4}) (\d{2}):(\d{2}):(\d{2})',
      ).firstMatch(value.trim());
      if (match == null) return null;
      final day = int.parse(match.group(1)!);
      final month = months[match.group(2)!] ?? 1;
      var year = int.parse(match.group(3)!);
      if (year < 100) year += 2000;
      return DateTime.utc(
        year,
        month,
        day,
        int.parse(match.group(4)!),
        int.parse(match.group(5)!),
        int.parse(match.group(6)!),
      );
    } catch (_) {
      return null;
    }
  }
}

class _ParsedCookie {
  _ParsedCookie(this.name, this.value, this.host, this.expiresAt, this.deleted);

  final String name;
  final String value;
  final String host;
  final int? expiresAt;
  final bool deleted;

  bool get expired => deleted;
}
