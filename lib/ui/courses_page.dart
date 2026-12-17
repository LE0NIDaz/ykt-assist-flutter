import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:async';

import '../api/cloud_api.dart';
import '../state/cloud_config.dart';
import '../api/courses.dart';
import '../api/lesson.dart';
import '../core/errors.dart';
import '../core/http.dart';
import '../core/log.dart';
import '../core/session_bus.dart';
import '../models/course.dart';
import '../models/credential.dart';
import '../models/user.dart';
import '../state/accounts.dart';
import '../state/credentials.dart';
import '../state/sync.dart';
import 'classroom_page.dart';
import 'login_page.dart';
import 'scan_page.dart';
import 'widgets.dart';

class CoursesPage extends StatefulWidget {
  const CoursesPage({super.key});

  @override
  State<CoursesPage> createState() => _CoursesPageState();
}

class _CoursesPageState extends State<CoursesPage> {
  bool _loading = false;
  bool _sessionExpired = false;
  String? _error;
  List<ActiveClassroom> _actives = const [];
  List<CourseResource> _courses = const [];

  RainUser? get _user => AccountStore.instance.current;




  Timer? _autoTimer;
  String? _autoEnteredLesson;
  bool _autoEntering = false;

  @override
  void initState() {
    super.initState();
    AccountStore.instance.revision.addListener(_onAccountChanged);
    SessionBus.expiredTick.addListener(_onSessionExpired);
    _load();
    _restartAutoTimer();
  }

  /// 二维码诊断：扫一个码，同时跑所有签到路径，结果弹窗 + 写入日志。


  /// 定时刷新：只在 App 前台时跑，发现新的开课就自动进班。
  void _restartAutoTimer() {
    _autoTimer?.cancel();
    final user = _user;
    if (user == null) return;
    final settings = SyncSettings.load(user);
    if (!settings.autoEnter) return;
    final seconds = settings.autoEnterSeconds.clamp(15, 600);
    Log.i('自动入课：每 $seconds 秒检查一次');
    _autoTimer = Timer.periodic(Duration(seconds: seconds), (_) => _autoCheck());
  }

  Future<void> _autoCheck() async {
    final user = _user;
    if (user == null || _autoEntering || !mounted) return;
    final settings = SyncSettings.load(user);
    if (!settings.autoEnter) {
      _autoTimer?.cancel();
      return;
    }
    try {
      final http = await RainHttp.forUser(user.server, user.uid);
      final lessons = await fetchOnLessons(http, user.uid);
      if (!mounted || lessons.isEmpty) return;
      final target = lessons.first;
      if (target.lessonId == _autoEnteredLesson) return;
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) {
        Log.i('自动入课：检测到 ${target.lessonId}，但当前不在首页，跳过');
        return;
      }
      _autoEntering = true;
      _autoEnteredLesson = target.lessonId;
      Log.i('自动入课：发现课堂 ${target.lessonId}，正在进入');
      await _enterLesson(target.lessonId, fromServer: true);
      if (mounted) Log.i('自动入课：已进入 ${target.lessonId}');
    } catch (e) {
      Log.w('自动入课检查失败：$e');
    } finally {
      _autoEntering = false;
    }
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    AccountStore.instance.revision.removeListener(_onAccountChanged);
    SessionBus.expiredTick.removeListener(_onSessionExpired);
    super.dispose();
  }

  void _onSessionExpired() {
    if (!mounted) return;
    setState(() => _sessionExpired = true);
  }

  void _onAccountChanged() {
    if (!mounted) return;
    setState(() {
      _actives = const [];
      _courses = const [];
    });
    _load();
    _restartAutoTimer();
  }

  Future<void> _load() async {
    final user = _user;
    if (user == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final http = await RainHttp.forUser(user.server, user.uid);
      // 只发一次 learning_list：之前 fetchActiveClassrooms 与这里各发一次，日志里能看到重复请求。
      final lessons = await fetchOnLessons(http, user.uid);
      final courses = await fetchCourseList(http, user.uid);
      if (!mounted) return;
      setState(() {
        _actives = combineActiveClassrooms(lessons, courses);
        _courses = courses;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is RainException ? e.message : '$e';
      });
    }
  }

  Future<void> _goLogin() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const LoginPage()),
    );
    if (mounted) _load();
  }

  /// 入课：有本机凭证直接进；没有则先确认再签到。
  Future<void> _enterLesson(
    String lessonId, {
    String? courseName,
    bool fromServer = false,
    String? qrContent,
  }) async {
    final user = _user;
    if (user == null) {
      await _goLogin();
      return;
    }
    // 服务端给的就是有效 ID，不要再拿长度规则卡它；只有手输才校验。
    if (!fromServer && !isValidLessonId(lessonId)) {
      showMessage(context, '课堂 ID 格式不正确：需要纯数字的课堂 ID（不是课程 ID 或网址）');
      return;
    }
    final existing = await CredentialStore.get(user.server, user.uid, lessonId);
    if (existing == null) {
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('未找到课堂凭证'),
          content: Text('本机没有课堂 $lessonId 的凭证。是否签到并进入课堂？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('签到并进入')),
          ],
        ),
      );
      if (confirmed != true) return;
      await _checkin(lessonId, courseName: courseName, qrContent: qrContent);
      return;
    }
    if (!mounted) return;
    _openClassroom(existing);
  }

  Future<void> _checkin(String lessonId, {String? courseName, String? qrContent}) async {
    final user = _user;
    if (user == null) return;
    setState(() => _loading = true);
    try {
      final http = await RainHttp.forUser(user.server, user.uid);
      CheckinResult result;
      final hasQr = qrContent != null && qrContent.isNotEmpty;
      if (hasQr) {
        // 扫到的就是签到码：先换票，直接签入（动态二维码课堂只认这条路）
        try {
          Log.i('二维码签到：先换票（${qrContent.length} 字符）');
          final ticket = await verifyQrTicket(http, uid: user.uid, qrContent: qrContent);
          Log.i('二维码签到：拿到 ticket（${ticket.length} 字符），提交 checkin');
          result = await checkinLesson(
            http,
            uid: user.uid,
            lessonId: lessonId,
            ticket: ticket,
          );
          Log.i('二维码签到：成功');
          if (!mounted) return;
          setState(() => _loading = false);
          final credential = ClassroomCredential(
            server: user.server,
            uid: user.uid,
            lessonId: lessonId,
            bearer: result.bearer,
            lessonToken: result.lessonToken,
            lessonName: courseName,
            courseName: courseName,
            savedAt: DateTime.now().millisecondsSinceEpoch,
          );
          await CredentialStore.save(credential);
          if (!mounted) return;
          _openClassroom(credential);
          return;
        } catch (e) {
          Log.w('二维码换票失败，退回普通入课：$e');
        }
      }
      try {
        result = await checkinLesson(http, uid: user.uid, lessonId: lessonId);
      } on RainException catch (e) {
        if (e.code != 50070 || !hasQr) rethrow;
        Log.i('入课被拒（50070），再次尝试换票');
        final ticket = await verifyQrTicket(http, uid: user.uid, qrContent: qrContent);
        result = await checkinLesson(
          http,
          uid: user.uid,
          lessonId: lessonId,
          ticket: ticket,
        );
      }
      final credential = ClassroomCredential(
        server: user.server,
        uid: user.uid,
        lessonId: lessonId,
        bearer: result.bearer,
        lessonToken: result.lessonToken,
        lessonName: courseName,
        courseName: courseName,
        savedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await CredentialStore.save(credential);
      if (!mounted) return;
      setState(() => _loading = false);
      await _runSyncCheckin(user, lessonId, courseName);
      if (!mounted) return;
      _openClassroom(credential);
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      showMessage(context, e is RainException ? e.message : '$e');
    }
  }

  /// 扫码后选择：仅本机 / 本机全部并发 / 上传云端。返回 false 表示已处理完、不用再入课。
  /// 扫码后按设置里预先选好的方式直接执行（码只有约 8 秒，不能再弹窗问）。
  Future<bool> _chooseQrMode(String qrContent, String lessonId) async {
    final user = _user;
    if (user == null) return true;
    final mode = SyncSettings.load(user).qrMode;

    if (mode == 'cloud') {
      final cloud = CloudConfig.load();
      if (cloud.configured) {
        final message = await _uploadQrToCloud(cloud, qrContent);
        if (mounted) showMessage(context, message);
        return false;
      }
      Log.w('扫码模式选了云端，但没配置服务器，改用仅本机');
    }

    if (mode == 'local-all') {
      final others = AccountStore.instance.othersOn(user.server);
      if (others.isNotEmpty) {
        final results = await SyncRunner.syncQrConcurrent(
          targets: others,
          lessonId: lessonId,
          qrContent: qrContent,
        );
        if (mounted) {
          final ok = results.where((e) => e.ok).length;
          showMessage(context, '本机并发签到：成功 $ok / ${results.length}');
        }
      }
    }

    return true;
  }

  Future<String> _uploadQrToCloud(CloudConfig cloud, String qrContent) async {
    try {
      final results = await CloudApi(cloud).submitQr(qrContent);
      if (results.isEmpty) return '云端没有返回结果';
      final ok = results.where((e) => e['ok'] == true).length;
      return '云端签到：成功 $ok / ${results.length}';
    } catch (e) {
      return '上传云端失败：$e';
    }
  }

  Future<void> _runSyncCheckin(RainUser user, String lessonId, String? courseName) async {
    final settings = SyncSettings.load(user);
    if (!settings.syncCheckin) return;
    final targets = settings.targets(user, AccountStore.instance.othersOn(user.server));
    if (targets.isEmpty) return;
    final results = await SyncRunner.syncCheckin(
      current: user,
      targets: targets,
      lessonId: lessonId,
      lessonName: courseName,
    );
    if (!mounted) return;
    final ok = results.where((e) => e.ok).length;
    final failed = results.length - ok;
    showMessage(
      context,
      failed == 0 ? '同步签到完成：$ok 个账号' : '同步签到：成功 $ok，失败 $failed',
    );
  }

  void _openClassroom(ClassroomCredential credential) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ClassroomPage(credential: credential),
      ),
    );
  }

  Future<void> _manualEntry() async {
    final controller = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (context) {
        String? error;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            void submit() {
              final text = controller.text.trim();
              if (!isValidLessonId(text)) {
                setDialogState(() {
                  error = text.isEmpty
                      ? '请输入课堂 ID'
                      : '这不是有效的课堂 ID：需要 1~10 位数字，课程 ID / 班级 ID / 网址都不行';
                });
                return;
              }
              Navigator.pop(context, text);
            }

            return AlertDialog(
              title: const Text('使用课堂 ID 入课'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: controller,
                    keyboardType: TextInputType.number,
                    autofocus: true,
                    onSubmitted: (_) => submit(),
                    decoration: InputDecoration(
                      labelText: '课堂 ID',
                      helperText: '1~10 位数字，来自老师分享的课堂 ID 或签到页',
                      errorText: error,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
                FilledButton(onPressed: submit, child: const Text('入课')),
              ],
            );
          },
        );
      },
    );
    if (value == null || value.isEmpty) return;
    await _enterLesson(value);
  }

  Future<void> _scanEntry() async {
    final user = _user;
    if (user == null) {
      await _goLogin();
      return;
    }
    final scanned = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScanPage()),
    );
    if (scanned == null || scanned.isEmpty) return;
    await _handleScannedQr(scanned);
  }

  /// 从相册图片里识别二维码并走同样的入课/签到流程（不需要先进课堂）。


  Future<void> _handleScannedQr(String scanned) async {
    final user = _user;
    if (user == null) return;
    final text = scanned.trim();
    if (isValidLessonId(text)) {
      await _enterLesson(text);
      return;
    }
    try {
      final http = await RainHttp.forUser(user.server, user.uid);
      final lessonId = await resolveDynamicQr(http, uid: user.uid, url: text);
      if (!mounted) return;
      if (!await _chooseQrMode(text, lessonId)) return;
      await _enterLesson(lessonId, fromServer: true, qrContent: text);
    } catch (e) {
      if (!mounted) return;
      showMessage(context, e is RainException ? e.message : '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = _user;
    final theme = Theme.of(context);
    if (user == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('雨课堂助手')),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.school_outlined, size: 64, color: theme.colorScheme.primary),
              const SizedBox(height: 16),
              const Text('登录后查看正在上课的课堂'),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _goLogin,
                icon: const Icon(Icons.login),
                label: const Text('登录雨课堂'),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('课程'),
      ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FloatingActionButton.small(
            heroTag: 'scan',
            tooltip: '扫码入课',
            onPressed: _scanEntry,
            child: const Icon(Icons.qr_code_scanner),
          ),
          const SizedBox(height: 12),
          FloatingActionButton.extended(
            heroTag: 'manual',
            onPressed: _manualEntry,
            icon: const Icon(Icons.keyboard),
            label: const Text('课堂 ID'),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 96),
          children: [
            if (_sessionExpired)
              Container(
                margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: theme.colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.lock_outline, size: 18, color: theme.colorScheme.onErrorContainer),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '登录已失效：可能在其他设备登录了同一账号',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: theme.colorScheme.onErrorContainer),
                      ),
                    ),
                    TextButton(
                      onPressed: _goLogin,
                      child: const Text('重新登录'),
                    ),
                  ],
                ),
              ),
            const SectionTitle('正在上课'),
            if (_loading) const LinearProgressIndicator(),
            if (_error != null)
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(_error!),
                ),
              ),
            if (!_loading && _actives.isEmpty)
              const ListTile(
                leading: Icon(Icons.event_available_outlined),
                title: Text('当前没有正在进行的课堂'),
                subtitle: Text('可以下拉刷新，或用课堂 ID / 扫码入课'),
              ),
            ..._actives.map(
              (item) => Card(
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: ListTile(
                  leading: const Icon(Icons.play_circle_outline),
                  title: Text(item.title),
                  subtitle: Text(item.subtitle.isEmpty ? '课堂 ${item.lessonId}' : item.subtitle),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _enterLesson(item.lessonId, courseName: item.title, fromServer: true),
                  onLongPress: () {
                    showModalBottomSheet<void>(
                      context: context,
                      builder: (context) => SafeArea(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ListTile(
                              leading: const Icon(Icons.copy),
                              title: const Text('复制课堂 ID'),
                              subtitle: Text(item.lessonId),
                              onTap: () async {
                                await Clipboard.setData(ClipboardData(text: item.lessonId));
                                if (!context.mounted) return;
                                Navigator.pop(context);
                                showMessage(this.context, '已复制课堂 ID：${item.lessonId}');
                              },
                            ),
                            ListTile(
                              leading: const Icon(Icons.lock_open),
                              title: const Text('进入课堂'),
                              onTap: () {
                                Navigator.pop(context);
                                _enterLesson(item.lessonId, courseName: item.title, fromServer: true);
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SectionTitle('我的课程'),
            if (!_loading && _courses.isEmpty)
              const ListTile(
                leading: Icon(Icons.menu_book_outlined),
                title: Text('没有课程数据'),
              ),
            ..._courses.map(
              (course) => ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: Text(course.courseName),
                subtitle: Text(
                  [course.classroomName, if (course.teacherName != null) course.teacherName!]
                      .where((e) => e.isNotEmpty)
                      .join(' · '),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
