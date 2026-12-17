import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/courses.dart';
import '../api/feed.dart';
import '../core/android_keep_alive.dart';
import '../core/classroom_prefs.dart';
import '../core/errors.dart';
import '../core/http.dart';
import '../core/secure_store.dart';
import '../state/accounts.dart';
import '../state/ai.dart';
import '../state/credentials.dart';
import 'widgets.dart';

class CheckResult {
  CheckResult({required this.name, required this.ok, required this.detail, this.elapsedMs});

  final String name;
  final bool ok;
  final String detail;
  final int? elapsedMs;

  String get line =>
      '${ok ? '✅' : '❌'} $name${elapsedMs == null ? '' : '（${elapsedMs}ms）'}\n    $detail';
}

/// 自检：一次把当前账号的关键链路跑一遍，失败项直接给服务端原话。
class SelfCheckPage extends StatefulWidget {
  const SelfCheckPage({super.key});

  @override
  State<SelfCheckPage> createState() => _SelfCheckPageState();
}

class _SelfCheckPageState extends State<SelfCheckPage> {
  final List<CheckResult> _results = [];
  bool _running = false;

  Future<void> _run() async {
    if (_running) return;
    setState(() {
      _running = true;
      _results.clear();
    });

    void add(CheckResult result) {
      if (!mounted) return;
      setState(() => _results.add(result));
    }

    final user = AccountStore.instance.current;
    if (user == null) {
      add(CheckResult(name: '登录状态', ok: false, detail: '还没有登录账号'));
      setState(() => _running = false);
      return;
    }
    add(CheckResult(
      name: '当前账号',
      ok: true,
      detail: '${user.name} · ${user.server.label}（uid ${user.uid}）',
    ));

    final ai = AiConfig.load();
    add(CheckResult(
      name: 'AI 配置',
      ok: ai.configured,
      detail: ai.configured
          ? '${ai.model} @ ${ai.endpoint}'
          : '未配置（不影响签到/课件）',
    ));

    add(CheckResult(
      name: '凭证存储',
      ok: SecureStore.available,
      detail: SecureStore.describe(),
    ));

    final keepAliveOn = ClassroomPrefs.keepAliveSupported && ClassroomPrefs.backgroundKeepAlive;
    if (Platform.isAndroid) {
      var running = await AndroidKeepAlive.isRunning();
      final permitted = await AndroidKeepAlive.hasNotificationPermission();
      // 服务是「按需启动」的：开关开着但当前不在课堂时可能还没跑，
      // 这里先尝试拉起一次再判定，避免把"还没进课"误报成故障。
      var triedStart = false;
      if (keepAliveOn && !running) {
        triedStart = true;
        await BackgroundKeepAlive.start();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        running = await AndroidKeepAlive.isRunning();
      }
      add(CheckResult(
        name: '后台保活',
        ok: !keepAliveOn || running,
        detail: keepAliveOn
            ? (running
                ? '前台服务运行中${triedStart ? '（自检时已拉起）' : ''}${permitted ? '' : '（通知权限未授予，通知会被隐藏）'}'
                : '开关已开但服务未能启动，检查系统「后台运行/自启动」限制')
            : '未开启（安卓需前台服务）',
      ));
    } else {
      add(CheckResult(
        name: '后台保活',
        ok: true,
        detail: keepAliveOn ? '已开启（静音音频）' : '未开启',
      ));
    }

    final http = await RainHttp.forUser(user.server, user.uid);

    Future<void> probe(String name, Future<String> Function() body) async {
      final started = DateTime.now();
      try {
        final detail = await body();
        add(CheckResult(
          name: name,
          ok: true,
          detail: detail,
          elapsedMs: DateTime.now().difference(started).inMilliseconds,
        ));
      } catch (e) {
        final text = e is RainException
            ? '${e.message}${e.code == null ? '' : '（code ${e.code}）'}'
            : '$e';
        add(CheckResult(
          name: name,
          ok: false,
          detail: text,
          elapsedMs: DateTime.now().difference(started).inMilliseconds,
        ));
      }
    }

    await probe('账号资料 /v/course_meta/user_info', () async {      final result = await http.jsonOk('/v/course_meta/user_info', uid: user.uid);
      final profile = result.dataMap['user_profile'];
      final name = profile is Map ? profile['name']?.toString() ?? '' : '';
      return '登录有效$name'.trim();
    });

    await probe('课程列表 learning_list', () async {
      final courses = await fetchCourseList(http, user.uid);
      return '${courses.length} 门课程';
    });

    if (ai.configured) {
      await probe('AI 连接', () => AiClient.testConnection(ai));
    }

    List<String> activeLessonIds = const [];
    await probe('正在上课 on-lesson', () async {
      final lessons = await fetchOnLessons(http, user.uid);
      activeLessonIds = lessons.map((e) => e.lessonId).toList();
      return lessons.isEmpty ? '当前没有正在进行的课堂' : '${lessons.length} 个：${activeLessonIds.join('、')}';
    });

    await probe('动态 activities/received', () async {
      final page = await fetchFeed(http, uid: user.uid, size: 5);
      return '${page.items.length} 条动态';
    });

    final saved = await CredentialStore.allFor(user.server, user.uid);
    add(CheckResult(
      name: '本机课堂凭证',
      ok: saved.isNotEmpty,
      detail: saved.isEmpty
          ? '没有保存的课堂凭证（进课堂时会签到获取）'
          : saved.map((e) => '${e.displayName}（lesson ${e.lessonId}）').join('；'),
    ));

    // 只在有凭证时测课件接口，避免产生额外签到。
    if (saved.isNotEmpty) {
      final credential = saved.first;
      await probe('课件 presentation/fetch', () async {
        final result = await http.json(
          '/api/v3/lesson/presentation/fetch',
          uid: user.uid,
          bearer: credential.bearer,
          query: {'presentation_id': '0'},
        );
        if (result.code == 401 || result.code == 403) {
          throw RainException('课堂凭证已失效，需要重新签到', code: result.code);
        }
        // 用不存在的 presentation_id 只是为了验证鉴权和连通，返回业务错误也算通。
        return '接口可达（用占位 ID 探测，业务返回 code=${result.code}）';
      });
    }

    if (mounted) setState(() => _running = false);
  }

  Future<void> _copy() async {
    final text = _results.map((e) => e.line).join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showMessage(context, '已复制自检结果');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('自检'),
        actions: [
          IconButton(
            tooltip: '复制结果',
            onPressed: _results.isEmpty ? null : _copy,
            icon: const Icon(Icons.copy_all),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '逐项检查登录、课程、动态、课堂凭证和课件接口；只读探测，不会签到或提交任何内容。',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: _running ? null : _run,
                  icon: _running
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.play_arrow),
                  label: Text(_running ? '检测中' : '开始检测'),
                ),
              ],
            ),
          ),
          if (_results.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: LinearProgressIndicator(
                value: _running ? null : 1,
                minHeight: 3,
              ),
            ),
          Expanded(
            child: _results.isEmpty
                ? const Center(child: Text('点「开始检测」跑一遍'))
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: _results.length,
                    separatorBuilder: (_, _) => const Divider(),
                    itemBuilder: (context, index) {
                      final result = _results[index];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          result.ok ? Icons.check_circle : Icons.error_outline,
                          color: result.ok ? Colors.green : theme.colorScheme.error,
                        ),
                        title: Text(
                          '${result.name}${result.elapsedMs == null ? '' : '  ·  ${result.elapsedMs}ms'}',
                          style: theme.textTheme.titleSmall,
                        ),
                        subtitle: SelectableText(
                          result.detail,
                          style: theme.textTheme.bodySmall,
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
