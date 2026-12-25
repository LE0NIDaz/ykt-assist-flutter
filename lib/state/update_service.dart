import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../core/log.dart';
import '../core/media_store.dart';
import '../core/prefs.dart';

const _repo = 'LE0NIDaz/ykt-assist-flutter';

class UpdateMirror {
  const UpdateMirror(this.id, this.name, this.prefix, this.description);

  final String id;
  final String name;
  final String prefix;
  final String description;
}

/// 内置的镜像前缀。拼法：前缀 + GitHub 原始链接。
const updateMirrors = <UpdateMirror>[
  UpdateMirror('gh-proxy-com', 'gh-proxy.com', 'https://gh-proxy.com/', '国内常用，速度一般较快'),
  UpdateMirror('gh-proxy-org', 'gh-proxy.org', 'https://gh-proxy.org/', '同系列备用'),
  UpdateMirror('ghfast-top', 'ghfast.top', 'https://ghfast.top/', '国内常用'),
  UpdateMirror('gh-llkk', 'gh.llkk.cc', 'https://gh.llkk.cc/', '备用镜像'),
  UpdateMirror('ghproxy-net', 'ghproxy.net', 'https://ghproxy.net/', '备用镜像（可能较慢）'),
];

enum UpdateNecessity { optional, required }

/// 从更新说明里读“必要性”。约定格式（任选其一）：
///   必要性：必须更新 / 必要性：可选更新
///   [必须更新] / 【必须更新】
UpdateNecessity necessityFromNotes(String notes) {
  final m = RegExp(r'(?:更新)?必要性\s*[：:]\s*(必须|可选|推荐)').firstMatch(notes);
  if (m != null) {
    return m.group(1) == '必须' ? UpdateNecessity.required : UpdateNecessity.optional;
  }
  if (RegExp(r'[\[【（(]\s*必须更新\s*[\]】）)]').hasMatch(notes)) {
    return UpdateNecessity.required;
  }
  return UpdateNecessity.optional;
}

class UpdateInfo {
  UpdateInfo({
    required this.version,
    required this.notes,
    required this.htmlUrl,
    required this.assets,
  });

  final String version;
  final String notes;
  final String htmlUrl;
  final Map<String, String> assets;

  UpdateNecessity get necessity => necessityFromNotes(notes);

  String get releasePageUrl =>
      htmlUrl.isNotEmpty ? htmlUrl : 'https://github.com/$_repo/releases/latest';

  String assetUrl(String name) =>
      assets[name] ?? 'https://github.com/$_repo/releases/download/v$version/$name';

  Map<String, dynamic> toJson() => {
        'version': version,
        'notes': notes,
        'htmlUrl': htmlUrl,
        'assets': assets,
      };

  factory UpdateInfo.fromJson(Map<String, dynamic> j) => UpdateInfo(
        version: '${j['version'] ?? ''}',
        notes: '${j['notes'] ?? ''}',
        htmlUrl: '${j['htmlUrl'] ?? ''}',
        assets: j['assets'] is Map
            ? {
                for (final e in (j['assets'] as Map).entries) '${e.key}': '${e.value}',
              }
            : const {},
      );
}

class UpdateDownloadResult {
  UpdateDownloadResult({required this.name, required this.displayPath, this.contentUri});

  final String name;
  final String displayPath;
  final String? contentUri;

  bool get canInstall => contentUri != null && contentUri!.isNotEmpty;
  bool get isIpa => name.endsWith('.ipa');
}

class _Source {
  const _Source(this.id, this.url, this.kind);

  final String id;
  final String url;
  final String kind;
}

/// 更新检查与下载。
///
/// 检查：多源回退（GitHub API 直连 → 镜像 API → Atom），单源 2.5 秒超时、总共
/// 7 秒预算；成功结果写到本地 pending，下次启动可以直接用；结果是否展示由界面
/// （课程首页横幅）决定。
class UpdateService {
  UpdateService._();

  static final UpdateService instance = UpdateService._();

  static const _pendingKey = 'update.pending';
  static const _dismissedKey = 'update.dismissed_version';
  static const _lastSourceKey = 'update.last_source';
  static const _perSourceTimeout = Duration(milliseconds: 2500);
  static const _totalBudget = Duration(seconds: 7);

  final ValueNotifier<UpdateInfo?> available = ValueNotifier<UpdateInfo?>(null);

  String? _version;
  bool _startupTried = false;

  Future<String> currentVersion() async {
    if (_version != null) return _version!;
    final info = await PackageInfo.fromPlatform();
    _version = info.version;
    return _version!;
  }

  static List<int> _parts(String v) {
    final s = v.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
    return s
        .split('.')
        .map((e) => int.tryParse(e.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
  }

  static int compareVersions(String a, String b) {
    final pa = _parts(a), pb = _parts(b);
    final n = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < n; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  /// 启动时静默检查：只做一次；先读上次留下的 pending，再去网络查。
  Future<void> startupCheck() async {
    if (_startupTried) return;
    _startupTried = true;
    await _loadPending();
    try {
      final info = await _fetchLatest();
      if (info != null) await _consider(info);
    } catch (_) {
      // 静默失败：什么都不做，下次启动再说
    }
  }

  Future<void> _loadPending() async {
    final raw = Prefs.getString(_pendingKey);
    if (raw == null) return;
    UpdateInfo? info;
    try {
      final m = jsonDecode(raw);
      if (m is Map) info = UpdateInfo.fromJson(Map<String, dynamic>.from(m));
    } catch (_) {
      info = null;
    }
    if (info == null || info.version.isEmpty) {
      await Prefs.remove(_pendingKey);
      return;
    }
    final current = await currentVersion();
    if (compareVersions(info.version, current) <= 0) {
      await Prefs.remove(_pendingKey);
      return;
    }
    if (Prefs.getString(_dismissedKey) == info.version) return;
    available.value = info;
  }

  Future<void> _consider(UpdateInfo info) async {
    final current = await currentVersion();
    if (compareVersions(info.version, current) <= 0) {
      await Prefs.remove(_pendingKey);
      available.value = null;
      return;
    }
    await Prefs.setString(_pendingKey, jsonEncode(info.toJson()));
    if (Prefs.getString(_dismissedKey) != info.version) {
      available.value = info;
    }
  }

  /// 设置页手动检查：不看“跳过此版本”，一定给结果（已是最新返回 null）。
  Future<UpdateInfo?> manualCheck() async {
    final info = await _fetchLatest();
    if (info == null) return null;
    final current = await currentVersion();
    if (compareVersions(info.version, current) <= 0) {
      await Prefs.remove(_pendingKey);
      available.value = null;
      return null;
    }
    await Prefs.setString(_pendingKey, jsonEncode(info.toJson()));
    available.value = info;
    return info;
  }

  /// 横幅点叉：记下忽略的版本，之后同一版本不再提示，直到出现更新的版本。
  Future<void> dismiss(String version) async {
    await Prefs.setString(_dismissedKey, version);
    if (available.value?.version == version) available.value = null;
  }

  Future<UpdateInfo?> _fetchLatest() async {
    final watch = Stopwatch()..start();
    Object? lastError;
    for (final source in _sources()) {
      final remaining = _totalBudget - watch.elapsed;
      if (remaining <= Duration.zero) break;
      final timeout = remaining < _perSourceTimeout ? remaining : _perSourceTimeout;
      try {
        final info = await _fetchSource(source, timeout);
        if (info != null && info.version.isNotEmpty) {
          await Prefs.setString(_lastSourceKey, source.id);
          return info;
        }
      } catch (e) {
        lastError = e;
      }
    }
    throw Exception('所有更新源都失败了${lastError == null ? '' : '：$lastError'}');
  }

  List<_Source> _sources() {
    final api = 'https://api.github.com/repos/$_repo/releases/latest';
    final atom = 'https://github.com/$_repo/releases.atom';
    final list = <_Source>[
      _Source('api.direct', api, 'api'),
      for (final m in updateMirrors) _Source('api.${m.id}', '${m.prefix}$api', 'api'),
      _Source('atom.direct', atom, 'atom'),
      for (final m in updateMirrors) _Source('atom.${m.id}', '${m.prefix}$atom', 'atom'),
    ];
    final last = Prefs.getString(_lastSourceKey);
    if (last != null && last.isNotEmpty) {
      final idx = list.indexWhere((s) => s.id == last);
      if (idx > 0) list.insert(0, list.removeAt(idx));
    }
    return list;
  }

  Future<UpdateInfo?> _fetchSource(_Source source, Duration timeout) async {
    final dio = Dio(
      BaseOptions(
        connectTimeout: timeout,
        receiveTimeout: timeout,
        sendTimeout: timeout,
        responseType: ResponseType.plain,
        headers: {'User-Agent': 'ykt-assist-updater', 'Accept': 'application/json, text/xml, */*'},
        validateStatus: (s) => s != null && s >= 200 && s < 300,
      ),
    );
    final res = await dio.get<String>(source.url);
    final body = res.data ?? '';
    if (source.kind == 'api') return _parseApi(body);
    return _parseAtom(body);
  }

  UpdateInfo? _parseApi(String body) {
    final data = jsonDecode(body);
    if (data is! Map) throw const FormatException('不是发布信息');
    final tag = '${data['tag_name'] ?? ''}'.trim();
    if (tag.isEmpty) throw const FormatException('缺少版本号');
    final assets = <String, String>{};
    final rawAssets = data['assets'];
    if (rawAssets is List) {
      for (final a in rawAssets) {
        if (a is Map && a['name'] != null && a['browser_download_url'] != null) {
          assets['${a['name']}'] = '${a['browser_download_url']}';
        }
      }
    }
    return UpdateInfo(
      version: tag.replaceFirst(RegExp(r'^[vV]'), ''),
      notes: '${data['body'] ?? ''}',
      htmlUrl: '${data['html_url'] ?? ''}',
      assets: assets,
    );
  }

  UpdateInfo? _parseAtom(String xml) {
    final entry = RegExp(r'<entry[\s>][\s\S]*?</entry>').firstMatch(xml)?.group(0);
    if (entry == null) throw const FormatException('没有发布条目');
    final titleRaw = RegExp(r'<title[^>]*>([\s\S]*?)</title>').firstMatch(entry)?.group(1) ?? '';
    final title = _htmlText(titleRaw);
    final vm = RegExp(r'v?(\d+(?:\.\d+)+)').firstMatch(title);
    if (vm == null) throw const FormatException('无法解析版本号');
    final version = vm.group(1)!;
    final tag = RegExp(r'v?\d+(?:\.\d+)+').firstMatch(title)?.group(0) ?? 'v$version';
    final link = RegExp(r'<link[^>]*href="([^"]+)"').firstMatch(entry)?.group(1) ?? '';
    final content = RegExp(r'<content[^>]*>([\s\S]*?)</content>').firstMatch(entry)?.group(1) ?? '';
    final assets = <String, String>{};
    for (final name in const ['ykt-arm64.apk', 'ykt-armv7.apk', 'ykt-assist-unsigned.ipa']) {
      assets[name] = 'https://github.com/$_repo/releases/download/$tag/$name';
    }
    return UpdateInfo(
      version: version,
      notes: _htmlText(content),
      htmlUrl: link,
      assets: assets,
    );
  }

  static String _htmlText(String input) {
    var s = input
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&');
    s = s.replaceAll(RegExp(r'<br\s*/?>'), '\n').replaceAll('</p>', '\n');
    s = s.replaceAll(RegExp(r'<[^>]+>'), '');
    return s.trim();
  }

  /// 当前平台对应的安装包资产名（UI 拼镜像/失败提示用）。
  String assetNameForPlatform() => _assetNameForPlatform();

  String _assetNameForPlatform() {
    if (Platform.isIOS) return 'ykt-assist-unsigned.ipa';
    if (Platform.isAndroid) {
      try {
        if (Abi.current() == Abi.androidArm) return 'ykt-armv7.apk';
      } catch (_) {}
      return 'ykt-arm64.apk';
    }
    return 'ykt-arm64.apk';
  }

  /// 下载安装包。Android 存到公共下载目录（Download/雨课堂助手），
  /// iOS 存到文件 App 可见的 Documents/安装包。
  Future<UpdateDownloadResult> download(
    UpdateInfo info, {
    UpdateMirror? mirror,
    void Function(double progress)? onProgress,
  }) async {
    final name = _assetNameForPlatform();
    final direct = info.assetUrl(name);
    final url = mirror == null ? direct : '${mirror.prefix}$direct';
    final tmpDir = await getTemporaryDirectory();
    final tmp = File('${tmpDir.path}/$name');
    if (await tmp.exists()) await tmp.delete();
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(minutes: 10),
        headers: {'User-Agent': 'ykt-assist-updater'},
      ),
    );
    if (Platform.isIOS) {
      // iOS（尤其 5G 网络）优先 IPv6，TLS 握手在部分网络下会被中断；
      // 下载时改为优先连 IPv4 地址，失败再回退其它解析结果。
      dio.httpClientAdapter = IOHttpClientAdapter(createHttpClient: () {
        final client = HttpClient();
        client.connectionFactory = (uri, proxyHost, proxyPort) async {
          final addresses = await InternetAddress.lookup(uri.host)
              .timeout(const Duration(seconds: 8));
          final v4 = addresses.where((a) => a.type == InternetAddressType.IPv4).toList();
          final targets = v4.isNotEmpty ? v4 : addresses;
          Object? lastError;
          for (final addr in targets) {
            try {
              return await Socket.startConnect(addr, uri.port);
            } catch (e) {
              lastError = e;
            }
          }
          throw lastError ?? Exception('无法连接 ${uri.host}');
        };
        return client;
      });
    }
    try {
      await dio.download(
        url,
        tmp.path,
        onReceiveProgress: (received, total) {
          if (total > 0) onProgress?.call((received / total).clamp(0.0, 1.0));
        },
      );
    } catch (e) {
      Log.w('更新下载失败 url=$url：$e');
      rethrow;
    }
    try {
      if (Platform.isAndroid) {
        final bytes = await tmp.readAsBytes();
        final saved = await MediaStore.saveApk(bytes, name);
        if (saved == null) throw Exception('保存安装包失败');
        return UpdateDownloadResult(name: name, displayPath: saved.path, contentUri: saved.uri);
      }
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/安装包');
      if (!await dir.exists()) await dir.create(recursive: true);
      final out = File('${dir.path}/$name');
      await tmp.copy(out.path);
      final display = Platform.isIOS
          ? '文件 App → 我的 iPhone → 雨课堂助手 → 安装包 → $name'
          : out.path;
      return UpdateDownloadResult(name: name, displayPath: display);
    } finally {
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }
}
