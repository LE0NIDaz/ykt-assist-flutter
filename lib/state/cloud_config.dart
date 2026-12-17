import '../core/prefs.dart';

/// 云端签到服务器配置（地址 + 口令）。
class CloudConfig {
  CloudConfig({this.baseUrl = '', this.token = ''});

  final String baseUrl;
  final String token;

  static const _urlKey = 'cloud.base_url';
  static const _tokenKey = 'cloud.token';

  bool get configured => baseUrl.trim().isNotEmpty && token.trim().isNotEmpty;

  String get normalizedUrl {
    // 去掉粘贴带进来的空白、换行
    var url = baseUrl.replaceAll(RegExp(r'\s+'), '');
    if (url.isEmpty) return '';
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'https://$url';
    }
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }

    final uri = Uri.tryParse(url);
    if (uri == null) return url;

    // 公网域名一律只走 443：地址里带了端口就是粘贴错的（本地调试才需要端口）
    final isPrivate = uri.host.startsWith('192.168.') ||
        uri.host.startsWith('10.') ||
        uri.host.startsWith('127.0.0.1') ||
        uri.host == 'localhost' ||
        RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(uri.host);
    if (!isPrivate) {
      return 'https://${uri.host}';
    }
    return url;
  }

  static CloudConfig load() => CloudConfig(
        baseUrl: Prefs.getString(_urlKey) ?? '',
        token: Prefs.getString(_tokenKey) ?? '',
      );

  Future<void> save() async {
    await Prefs.setString(_urlKey, baseUrl.trim());
    await Prefs.setString(_tokenKey, token.trim());
  }

  static Future<void> clear() async {
    await Prefs.remove(_urlKey);
    await Prefs.remove(_tokenKey);
  }
}
