import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../api/courses.dart';
import '../api/lesson.dart';
import '../api/quiz.dart' as quiz_api;
import '../api/slides.dart';
import '../core/classroom_prefs.dart';
import '../core/errors.dart';
import '../core/http.dart';
import '../core/log.dart';
import '../core/prefs.dart';
import 'credentials.dart';
import '../models/credential.dart';
import '../models/location.dart';
import '../models/presentation.dart';
import '../models/quiz.dart';
import '../models/timeline.dart';
import '../models/user.dart';
import '../ws/classroom_socket.dart';
import 'ai.dart';
import 'quiz_cache.dart';
import 'accounts.dart';
import 'sync.dart';

/// 实时课堂控制器：课件、题目、签到、AI 缓存与自动提交都在这里。
class ClassroomController extends ChangeNotifier {
  ClassroomController({
    required this.http,
    required this.user,
    required this.credential,
  });

  final RainHttp http;
  final RainUser user;
  ClassroomCredential credential;

  Presentation? presentation;
  String? presentationError;
  bool presentationLoading = false;
  String? notice;
  String? errorText;

  /// 课堂凭证被服务端拒绝（hello 返回 authorize failed）时为 true。
  bool needRecheckin = false;

  SocketState socketState = SocketState.idle;

  /// 老师当前页（只由 WebSocket 翻页事件更新，手动翻页不会改它）。
  int teacherPage = 1;

  /// 我自己在看第几页。
  int viewPage = 1;

  /// 是否已经根据老师页初始化过 viewPage（进课堂时对齐一次）。
  bool _viewInitialized = false;

  /// 课件加载完成且 viewPage 已定稿；界面用它在首帧对齐 PageView/滚动位置。
  bool presentationSettled = false;

  bool lessonFinished = false;
  bool presentationFinished = false;

  LocationState? location;
  bool locationBusy = false;

  /// 二维码签到进行中。
  bool qrBusy = false;

  final Map<String, QuizItem> _items = {};
  final Map<String, ({int? dt, int? limit})> _pendingOpen = {};

  /// 待应用的答题缓存，等题目构建出来后一次吃掉。
  Map<String, dynamic> _quizCacheRaw = const {};
  Timer? _cacheSaveTimer;

  ClassroomSocket? _socket;
  Timer? _ticker;
  Timer? _reconnectTimer;
  bool _disposed = false;
  Timer? _autoSubmitTimer;
  String? _autoSubmitProblemId;
  int? _autoSubmitDueMs;

  bool prefetching = false;
  int prefetchDone = 0;
  int prefetchTotal = 0;
  bool _prefetchCancelled = false;

  String get title => credential.displayName;

  String get lessonId => credential.lessonId;

  bool get connected => socketState == SocketState.connected;

  List<QuizItem> get items {
    final list = _items.values.toList();
    list.sort((a, b) => a.pageNumber.compareTo(b.pageNumber));
    return list;
  }

  List<QuizItem> get unlockedItems => items.where((e) => e.unlocked).toList();

  QuizItem? get currentItem {
    for (final item in items) {
      if (item.pageNumber == viewPage) return item;
    }
    return null;
  }

  /// 我在看第几页（界面上的页码、上一页/下一页都基于它）。
  int get currentPage {
    final total = presentation?.slides.length ?? 0;
    if (total == 0) return 1;
    return viewPage.clamp(1, total);
  }

  /// 老师当前页（用于"老师在这一页"标注与定位按钮）。
  int get teacherPageClamped {
    final total = presentation?.slides.length ?? 0;
    if (total == 0) return 1;
    return teacherPage.clamp(1, total);
  }

  /// 我是否已经偏离了老师那一页。
  bool get awayFromTeacher => currentPage != teacherPageClamped;

  /// 跟随老师：老师翻页时自动跟过去；手动滑动/跳页会自动关掉。
  bool following = false;

  String get _followingKey => 'classroom.follow.$lessonId';

  void _persistFollowing() {
    // 跟随状态按课堂保存：切后台被系统回收/页面重建后仍能恢复。
    Prefs.setBool(_followingKey, following);
  }

  void setFollowing(bool value) {
    following = value;
    if (value) viewPage = teacherPageClamped;
    _persistFollowing();
    Log.i(value ? '开启跟随老师' : '关闭跟随老师');
    _safeNotify();
  }

  Slide? get currentSlide {
    final p = presentation;
    if (p == null || p.slides.isEmpty) return null;
    return p.slides[currentPage - 1];
  }

  /// 当前打开且未提交的题目，用于答题面板。
  QuizItem? itemByProblemId(String id) => _items[id];

  @override
  void dispose() {
    // 退出课堂前把答题状态落盘，下次进来直接恢复。
    if (!lessonFinished) {
      QuizCache.save(user.server, user.uid, lessonId, _items);
    }
    _cacheSaveTimer?.cancel();
    _disposed = true;
    _prefetchCancelled = true;
    _ticker?.cancel();
    _reconnectTimer?.cancel();
    _autoSubmitTimer?.cancel();
    final socket = _socket;
    _socket = null;
    socket?.dispose();
    super.dispose();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  /// 答题状态（AI 结果 / 草稿 / 已提交）延迟落盘，避免频繁写。
  void _scheduleCacheSave() {
    _cacheSaveTimer?.cancel();
    _cacheSaveTimer = Timer(const Duration(seconds: 2), () {
      if (_disposed || lessonFinished) return;
      QuizCache.save(user.server, user.uid, lessonId, _items);
    });
  }

  /// 动态二维码签到：用扫到的二维码原文换 ticket，再签入。
  ///
  /// 升级后 checkin 必须带 ticket；ticket 由 /api/v3/app/qr-code/verify
  /// 用二维码原文换取（服务端校验签名与时效，与是否用微信扫码无关）。
  Future<String?> submitScannedQr(String raw) async {
    final text = raw.trim();
    if (text.isEmpty) return '没扫到内容';
    qrBusy = true;
    _safeNotify();
    try {
      Log.i('二维码签到：原文长度=${text.length}，调用 qr-code/verify');
      final ticket = await verifyQrTicket(http, uid: user.uid, qrContent: text);
      Log.i('二维码签到：拿到 ticket（长度 ${ticket.length}），提交 checkin');
      final result = await checkinLesson(
        http,
        uid: user.uid,
        lessonId: lessonId,
        ticket: ticket,
      );
      credential = ClassroomCredential(
        server: credential.server,
        uid: credential.uid,
        lessonId: lessonId,
        bearer: result.bearer,
        lessonToken: result.lessonToken,
        lessonName: credential.lessonName,
        courseName: credential.courseName,
        savedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await CredentialStore.save(credential);
      Log.i('二维码签到：成功');
      notice = '已用二维码签到';
      _safeNotify();
      return null;
    } catch (e) {
      final message = e is RainException ? '${e.message}（code=${e.code}）' : '$e';
      Log.w('二维码签到失败：$message');
      return message;
    } finally {
      qrBusy = false;
      _safeNotify();
    }
  }

  /// 凭证失效后重新签到，并重连课堂。
  Future<String?> recheckin() async {
    try {
      final result = await checkinLesson(http, uid: user.uid, lessonId: lessonId);
      credential = ClassroomCredential(
        server: credential.server,
        uid: credential.uid,
        lessonId: lessonId,
        bearer: result.bearer,
        lessonToken: result.lessonToken,
        lessonName: credential.lessonName,
        courseName: credential.courseName,
        savedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await CredentialStore.save(credential);
      needRecheckin = false;
      notice = '已重新签到，正在重连课堂…';
      presentation = null;
      presentationError = null;
      _safeNotify();
      await _connect();
      return null;
    } catch (e) {
      return e is RainException ? e.message : '$e';
    }
  }

  /// 漏题补交：离开期间开放过、还没交的题。
  List<QuizItem> get missedItems => items.where((e) {
        if (!e.unlocked || e.submitted) return false;
        if (e.expired) return true;
        // 没有时限信息时无法算出到期，只能靠"老师已经推进"来判断是否错过。
        return e.closed && e.openDtMs == null;
      }).toList();

  /// 老师推进到下一题后，之前没交的题不再是"进行中"。
  void _closeOthers(String keepProblemId) {
    for (final item in _items.values.toList()) {
      if (item.problem.problemId == keepProblemId) continue;
      if (!item.unlocked || item.submitted || item.closed) continue;
      // 有时限的题由倒计时判断结束，不能被"下一题"提前判死
      // （老师同时开两道题时，前一道仍在有效时间内）。
      if (item.deadline != null && !item.expired) continue;
      _items[item.problem.problemId] = item.copyWith(closed: true);
    }
  }

  /// 全部收起（下课/结束放映）。
  void _closeAll() {
    for (final item in _items.values.toList()) {
      if (!item.unlocked || item.submitted || item.closed) continue;
      _items[item.problem.problemId] = item.copyWith(closed: true);
    }
  }

  final Set<String> _autoRetried = {};

  /// 横幅上的「一键补交」：不管自动开关，手动点就执行。
  Future<void> submitMissed() async {
    final pending = missedItems.where((e) => !_autoRetried.contains(e.problem.problemId)).toList();
    if (pending.isEmpty) {
      notice = '没有需要补交的题目';
      _safeNotify();
      return;
    }
    final config = AiConfig.load();
    notice = '正在补交 ${pending.length} 道题…';
    _safeNotify();
    for (final item in pending) {
      final id = item.problem.problemId;
      var suggestion = item.aiSuggestion;
      if (suggestion == null) {
        if (!config.configured) {
          notice = '补交需要先配置 AI（没有缓存答案）';
          _safeNotify();
          return;
        }
        try {
          suggestion = await analyze(item, configOverride: config);
        } catch (e) {
          Log.w('补交分析失败 page=${item.pageNumber}：$e');
          continue;
        }
      }
      if (!suggestion.usable) continue;
      _autoRetried.add(id);
      final error = await _performAutoSubmit(_items[id] ?? item, suggestion);
      if (error != null) Log.w('补交失败 page=${item.pageNumber}：$error');
    }
    notice = '补交完成';
    _safeNotify();
  }

  /// 回到课堂后用缓存答案补交漏掉的题（需要在设置里打开开关）。
  Future<void> retryMissedIfEnabled() async {
    if (!ClassroomPrefs.autoRetryMissed) return;
    final config = AiConfig.load();
    if (!config.autoSubmitEnabled) return;
    final pending = missedItems.where((e) => !_autoRetried.contains(e.problem.problemId)).toList();
    if (pending.isEmpty) return;
    Log.i('补交漏题：${pending.length} 道');
    for (final item in pending) {
      _autoRetried.add(item.problem.problemId);
      // 没有缓存答案时队列会现场分析，不再直接跳过。
      _maybeAutoSubmit(item);
    }
  }

  /// 从后台回到前台：iOS 会把 WebSocket 挂死而不报错，这里主动重建连接，
  /// 并补一次漏题处理，避免"切出去一会儿就错过开题"。
  ///
  /// 系统会连着发多次 resumed（系统弹窗、通知栏等都会触发），所以做了去抖：
  /// 5 秒内只处理一次；连接还活着就只补数据，不重建。
  DateTime? _lastResumeAt;
  int _resumeReconnects = 0;

  Future<void> handleAppResumed() async {
    if (_disposed) return;
    final now = DateTime.now();
    if (_lastResumeAt != null && now.difference(_lastResumeAt!) < const Duration(seconds: 5)) {
      return;
    }
    _lastResumeAt = now;

    // 只判断"连接是否还在"，不按"多久没收到消息"去猜。
    // 老师安静几分钟是完全正常的，以前按 20 秒判活会主动断开健康连接，
    // 表现出来就是"切后台几秒回来就提示重连"。死链交给 30 秒心跳去发现。
    if (!connected) {
      _resumeReconnects++;
      final ago = _lastMessageAt == null
          ? '从未收到消息'
          : '最近消息 ${now.difference(_lastMessageAt!).inSeconds} 秒前';
      Log.i('回到前台：连接已断开（$ago），重建（第 $_resumeReconnects 次）');
      notice = '已回到课堂，正在重连…';
      _safeNotify();
      await _connect();
      if (presentation == null && !lessonFinished) {
        unawaited(loadPresentationFromReport());
      }
    } else {
      Log.i('回到前台：连接仍在，不重连');
    }
    // 后台期间可能错过开题事件，补一次自动提交/补交。
    _autoSubmitUnlocked();
    await retryMissedIfEnabled();
    _safeNotify();
  }

  Future<void> start() async {
    // 恢复这堂课上次的“跟随老师”状态（页面重建后不丢）。
    following = Prefs.getBool(_followingKey) ?? false;
    // 进课堂先把上次缓存的答题状态读出来，等题目构建好后应用。
    _quizCacheRaw = QuizCache.load(user.server, user.uid, lessonId);
    _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) => _safeNotify());
    await _connect();
    // hello 没带课件 ID 时（日志里出现过），退一步从课堂报告里找 presentationId。
    Timer(const Duration(seconds: 5), () {
      if (_disposed || presentation != null || lessonFinished) return;
      loadPresentationFromReport();
    });
  }

  /// 兜底：用 classroom-report/student/detail 的 presentation[] 找到课件 ID 再 fetch。
  Future<void> loadPresentationFromReport() async {
    if (presentationLoading) return;
    presentationLoading = true;
    presentationError = null;
    _safeNotify();
    try {
      final report = await fetchLessonReport(http, user.uid, lessonId);
      final ids = report.presentations
          .map((e) => e.presentationId)
          .where((e) => e.isNotEmpty)
          .toList();
      if (ids.isEmpty) {
        presentationError = '这堂课目前没有可加载的课件（老师可能还没开始放映）';
        return;
      }
      await _loadPresentation(ids.first, force: true);
      if (presentation == null && presentationError == null) {
        presentationError = '课件接口没有返回页面';
      }
    } catch (e) {
      presentationError = e is RainException ? e.message : '$e';
    } finally {
      presentationLoading = false;
      _safeNotify();
    }
  }

  Future<void> _connect() async {
    if (_disposed) return;
    if (_connecting) return;
    _connecting = true;
    try {
      await _connectInternal();
    } finally {
      _connecting = false;
    }
  }

  bool _connecting = false;
  DateTime? _lastMessageAt;

  Future<void> _connectInternal() async {
    if (_disposed) return;
    // 换一个新连接前先释放旧连接，避免旧 socket 的回调干扰当前状态。
    final previous = _socket;
    _socket = null;
    previous?.dispose();
    final socket = ClassroomSocket(
      server: user.server,
      uid: user.uid,
      lessonId: lessonId,
      lessonToken: credential.lessonToken,
      cookieHeader: http.cookies.headerFor(Uri.parse(user.server.baseUrl)),
    );
    _socket = socket;
    socket.states.listen((state) {
      if (_socket != socket) return;
      socketState = state;
      _safeNotify();
      if (state == SocketState.closed && !lessonFinished && !_disposed) {
        _scheduleReconnect();
      }
    });
    socket.events.listen((event) {
      if (_socket != socket) return;
      _lastMessageAt = DateTime.now();
      _onEvent(event);
    });
    try {
      await socket.connect();
      notice = null;
    } catch (e) {
      notice = '课堂连接失败：$e';
      _scheduleReconnect();
    }
    _safeNotify();
  }

  void _scheduleReconnect() {
    if (_disposed || lessonFinished) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      if (_disposed || lessonFinished) return;
      if (connected || socketState == SocketState.connecting) return;
      _connect();
    });
  }

  void _onEvent(ClassroomEvent event) {
    switch (event.op) {
      case 'hello':
        final message = event.raw['message']?.toString();
        if (message == 'lesson finished') {
          lessonFinished = true;
          _closeAll();
          // 下课了就别再放静音音频耗电了，课件还能继续看。
          BackgroundKeepAlive.stop();
          QuizCache.clear(user.server, user.uid, lessonId);
          notice = '这堂课已结束，可以继续翻看课件';
          _safeNotify();
          return;
        }
        // authorize failed：本机保存的 lessonToken 已被服务端拒绝，需要重新签到。
        if (message != null && message.contains('authorize failed')) {
          needRecheckin = true;
          notice = '课堂凭证已失效（课堂可能重新开始过），请重新签到入课';
          Log.w('课堂凭证被拒绝：$message lesson=$lessonId');
          _safeNotify();
          return;
        }
        // 老师没在放映时 hello 不带 presentation，但 timeline 里有历史 slide 事件。
        final helloPres = event.presentationId ?? _presFromTimeline(event.timeline);
        if (helloPres != null) {
          _applySlide(event.slideNumber ?? _lastSlideNumber(event.timeline));
          _loadPresentation(helloPres, timeline: event.timeline);
        } else if (event.timeline.isNotEmpty) {
          _applyTimeline(event.timeline);
        }
        break;
      case 'showpresentation':
        _applySlide(event.slideNumber ?? _lastSlideNumber(event.timeline));
        final id = event.presentationId ?? _presFromTimeline(event.timeline);
        if (id != null) {
          _loadPresentation(id, timeline: event.timeline, force: true);
        } else if (event.timeline.isNotEmpty) {
          _applyTimeline(event.timeline);
        }
        break;
      case 'slide':
      case 'slidenav':
        _applySlide(event.slideNumber);
        // 老师中途换了课件时，这里也要跟着换。
        final livePres = event.presentationId;
        if (livePres != null && presentation?.presentationId != livePres) {
          _loadPresentation(livePres, force: true);
        }
        break;
      case 'unlockproblem':
        _handleUnlock(event);
        break;
      case 'extendtime':
        _handleExtend(event);
        break;
      case 'showfinished':
        presentationFinished = true;
        notice = '老师结束了放映，可以继续翻看课件';
        _safeNotify();
        break;
      case 'lessonfinished':
        lessonFinished = true;
        _closeAll();
        _clearAutoSubmit(notify: false);
        BackgroundKeepAlive.stop();
        QuizCache.clear(user.server, user.uid, lessonId);
        notice = '这堂课已结束，可以继续翻看课件';
        _safeNotify();
        break;
      case 'locationcheckinext':
        notice = '老师开始了位置签到';
        refreshLocation();
        break;
      case 'locationcheckinend':
        notice = '位置签到已结束';
        refreshLocation();
        break;
      case 'notification':
        // 服务端会通过这个通道发课堂通知，例如"老师开启了动态二维码签到"。
        final list = event.raw['notifications'];
        if (list is List && list.isNotEmpty) {
          final first = list.first;
          if (first is Map) {
            final content = first['content']?.toString();
            if (content != null && content.isNotEmpty) {
              notice = content;
              Log.i('课堂通知：$content');
              _safeNotify();
            }
          }
        }
        break;
      default:
        break;
    }
  }

  /// 老师翻页：只更新 teacherPage，不动我看的那一页。
  ///
  /// 进课堂/首次拿到课件时的第一次定位由 [presentation] 加载逻辑负责，
  /// 之后用户要跟上老师，点「定位到老师当前页」按钮（一次性跳转）。
  void _applySlide(int? slideNumber) {
    if (slideNumber == null || slideNumber < 1) return;
    final changed = teacherPage != slideNumber;
    teacherPage = slideNumber;
    if (following) {
      viewPage = teacherPageClamped;
    }
    if (changed) {
      Log.i('老师翻到第 $slideNumber 页${following ? '（跟随中）' : ''}');
    }
    _safeNotify();
  }

  /// 从 timeline 里反向找最后一个 slide 事件的课件 ID。
  ///
  /// 老师结束放映后 hello 不再带 presentation，但 timeline 仍保留历史页面，
  /// 原版 Android 客户端就是这么兜底的。
  String? _presFromTimeline(List<Map<String, dynamic>> timeline) =>
      presFromTimeline(timeline);

  /// timeline 里最后一个 slide 的页码（老师停在哪一页）。
  int? _lastSlideNumber(List<Map<String, dynamic>> timeline) =>
      lastSlideNumber(timeline);

  void _applyTimeline(List<Map<String, dynamic>> timeline) {
    // 老师最后停在哪一页：即使已经结束放映，也保持在这个位置。
    final lastPage = _lastSlideNumber(timeline);
    if (lastPage != null && lastPage >= 1) {
      teacherPage = lastPage;
    }
    final timelineProblems = problemsFromTimeline(timeline);
    for (final problem in timelineProblems) {
      _pendingOpen[problem.problemId] = (dt: problem.dtMs, limit: problem.limitSeconds);
    }
    if (timelineProblems.isNotEmpty) {
      _closeOthers(timelineProblems.last.problemId);
    }
    // 把时间线里已知的开放信息补到已有题目上。
    _pendingOpen.forEach((problemId, info) {
      final item = _items[problemId];
      if (item == null) return;
      _items[problemId] = item.copyWith(
        unlocked: true,
        openDtMs: info.dt,
        limitSeconds: info.limit,
      );
    });
    _safeNotify();
  }

  Future<void> _loadPresentation(
    String presentationId, {
    List<Map<String, dynamic>> timeline = const [],
    bool force = false,
  }) async {
    if (!force && presentation?.presentationId == presentationId) return;
    try {
      final loaded = await fetchLivePresentation(
        http,
        uid: user.uid,
        bearer: credential.bearer,
        presentationId: presentationId,
      );
      presentation = loaded;
      presentationError = null;
      _rebuildItems();
      if (timeline.isNotEmpty) _applyTimeline(timeline);
      // 首次拿到课件时对齐到老师那一页；之后老师翻页不再自动拖动我。
      if (!_viewInitialized) {
        viewPage = teacherPageClamped;
        _viewInitialized = true;
      } else {
        viewPage = viewPage.clamp(1, loaded.slides.length);
      }
      // 这一刻 viewPage 才是最终值，界面据此做一次性对齐。
      presentationSettled = true;
      _safeNotify();
      unawaited(retryMissedIfEnabled());
    } catch (e) {
      presentationError = e is RainException ? e.message : '$e';
      _safeNotify();
    }
  }

  Future<void> reloadPresentation() async {
    final id = presentation?.presentationId;
    if (id == null) return;
    presentationError = null;
    _safeNotify();
    await _loadPresentation(id, force: true);
  }

  void _rebuildItems() {
    final p = presentation;
    if (p == null) return;
    for (var i = 0; i < p.slides.length; i++) {
      final slide = p.slides[i];
      final problem = slide.problem;
      if (problem == null) continue;
      final pageNumber = i + 1;
      final existing = _items[problem.problemId];
      final pending = _pendingOpen[problem.problemId];
      final item = QuizItem(
        problem: problem,
        pageNumber: pageNumber,
        slideId: slide.id,
        slideIndex0: i,
        slideImage: slide.bestImage,
        unlocked: existing?.unlocked ?? pending != null,
        openDtMs: existing?.openDtMs ?? pending?.dt,
        limitSeconds: existing?.limitSeconds ?? pending?.limit,
        extendSeconds: existing?.extendSeconds ?? 0,
        draft: existing?.draft ?? AnswerDraft(),
        aiSuggestion: existing?.aiSuggestion,
        // 服务端课件里带 result 的题说明已经作答过；以服务端记录为准，
        // 避免本地缓存没来得及保存时被当作漏做而重复补交。
        submitted: (existing?.submitted ?? false) || problem.hasResult,
        submittedViaRetry: existing?.submittedViaRetry ?? false,
        closed: existing?.closed ?? false,
      );
      _items[problem.problemId] = item;
    }
    // 上次退出课堂前缓存的分析结果/草稿/已提交状态，回到这堂课直接恢复。
    QuizCache.apply(_quizCacheRaw, _items);
    _quizCacheRaw = const {};
    // 课件到得比开题事件晚时，这里补一次自动提交。
    _autoSubmitUnlocked();
  }

  void _handleUnlock(ClassroomEvent event) {
    final problemId = event.problemId;
    if (problemId == null) return;
    final limit = event.limitSeconds;
    final dt = event.dtMs;
    _pendingOpen[problemId] = (dt: dt, limit: limit);
    final existing = _items[problemId];
    if (existing == null) {
      // 课件还没加载完，先记住开放信息。
      _safeNotify();
      return;
    }
    final updated = existing.copyWith(unlocked: true, openDtMs: dt, limitSeconds: limit, closed: false);
    _items[problemId] = updated;
    _closeOthers(problemId);
    _scheduleCacheSave();
    notice = '第 ${updated.pageNumber} 页的题目已开放';
    Log.i('开题 problem=$problemId page=${updated.pageNumber} limit=$limit dt=$dt');
    _safeNotify();
    _maybeAutoSubmit(updated);
  }

  void _handleExtend(ClassroomEvent event) {
    final problemId = event.problemId;
    final extend = event.extendSeconds ?? 0;
    if (problemId != null && _items[problemId] != null) {
      final item = _items[problemId]!;
      _items[problemId] = item.copyWith(extendSeconds: item.extendSeconds + extend);
    } else {
      // 缺 prob 时关联到最近的开放题目。
      final candidates = unlockedItems.where((e) => !e.submitted).toList();
      if (candidates.isNotEmpty) {
        final item = candidates.last;
        _items[item.problem.problemId] = item.copyWith(extendSeconds: item.extendSeconds + extend);
      }
    }
    _safeNotify();
  }

  /// 手动翻页/跳页：只改我看的位置，不动 teacherPage；手动操作会自动关闭跟随。
  ///
  /// 注意：程序同步（跟随老师、首次对齐）也会触发 PageView.onPageChanged，
  /// 这时页码没变就不能当成用户手动翻页而取消跟随。
  void goToPage(int page) {
    final total = presentation?.slides.length ?? 0;
    if (total == 0) return;
    final target = page.clamp(1, total);
    final changed = target != viewPage;
    viewPage = target;
    if (following && changed) {
      following = false;
      _persistFollowing();
      Log.i('手动翻页，已停止跟随');
    }
    _safeNotify();
  }

  /// 一次性定位到老师当前页。
  void jumpToTeacher() {
    final total = presentation?.slides.length ?? 0;
    if (total == 0) return;
    viewPage = teacherPageClamped;
    _safeNotify();
  }

  void setDraft(String problemId, AnswerDraft draft) {
    final item = _items[problemId];
    if (item == null) return;
    // 用户正在改这题的草稿，说明他想自己交，撤掉待执行的自动提交。
    if (_autoSubmitProblemId == problemId) {
      _clearAutoSubmit(notify: false);
      notice = '你修改了第 ${item.pageNumber} 页的答案，已取消自动提交';
    }
    _items[problemId] = item.copyWith(draft: draft);
    _scheduleCacheSave();
    _safeNotify();
  }

  /// 待执行的自动提交还剩几秒；为 null 表示没有等待中的任务。
  int? get autoSubmitRemainingSeconds {
    final due = _autoSubmitDueMs;
    if (due == null) return null;
    final remain = ((due - DateTime.now().millisecondsSinceEpoch) / 1000).ceil();
    return remain < 0 ? 0 : remain;
  }

  /// 等待自动提交的题目。
  QuizItem? get autoSubmitTarget {
    final id = _autoSubmitProblemId;
    if (id == null) return null;
    return _items[id];
  }

  void _clearAutoSubmit({bool notify = true}) {
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    _autoSubmitProblemId = null;
    _autoSubmitDueMs = null;
    if (notify) _safeNotify();
  }

  /// 取消等待中的自动提交（用户手动干预）。
  void cancelAutoSubmit() {
    if (_autoSubmitProblemId == null) return;
    Log.i('自动提交已取消');
    _clearAutoSubmit(notify: false);
    notice = '已取消本次自动提交';
    _safeNotify();
  }

  // ---------- 位置签到 ----------

  Future<void> refreshLocation() async {
    locationBusy = true;
    _safeNotify();
    try {
      location = await fetchLocationState(http, uid: user.uid, bearer: credential.bearer);
      errorText = null;
    } catch (e) {
      errorText = e is RainException ? e.message : '$e';
    } finally {
      locationBusy = false;
      _safeNotify();
    }
  }

  /// 两点距离（米），用于日志里判断"离老师设的中心点还差多少"。
  double? _distanceMeters(double? lat1, double? lng1, double lat2, double lng2) {
    if (lat1 == null || lng1 == null) return null;
    const earthRadius = 6371000.0;
    double rad(double deg) => deg * math.pi / 180;
    final dLat = rad(lat2 - lat1);
    final dLng = rad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.sin(dLng / 2) * math.sin(dLng / 2);
    return earthRadius * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  Future<String?> submitLocation({required double lat, required double lng}) async {
    final state = location;
    if (state == null || !state.hasVerifiableTarget) {
      Log.w('位置签到跳过：没有可验证的目标（state=${state == null ? 'null' : 'need=${state.needLocationSignIn} signed=${state.signed}'}）');
      return '当前没有可用的签到坐标';
    }
    if (!isFiniteCoordinate(lat, lng)) {
      Log.w('位置签到跳过：坐标不合法 lat=$lat lng=$lng');
      return '坐标不合法';
    }
    Log.i(
      '位置签到提交 lat=$lat lng=$lng address=${state.address ?? ''} '
      'center=${state.centerLat},${state.centerLng} '
      'distance=${_distanceMeters(state.centerLat, state.centerLng, lat, lng)?.toStringAsFixed(1)}m '
      'mode=${state.mode} need=${state.needLocationSignIn} signed=${state.signed}',
    );
    locationBusy = true;
    _safeNotify();
    try {
      await submitLocationCheckin(
        http,
        uid: user.uid,
        bearer: credential.bearer,
        lessonId: lessonId,
        lat: lat,
        lng: lng,
        address: state.address ?? '',
      );
      Log.i('位置签到请求已提交，回查状态…');
      // 提交成功后再确认一次状态，只有 signed=true 才提示签到成功。
      final confirmed = await fetchLocationState(http, uid: user.uid, bearer: credential.bearer);
      location = confirmed;
      Log.i(
        '位置签到回查：signed=${confirmed.signed} need=${confirmed.needLocationSignIn} '
        'center=${confirmed.centerLat},${confirmed.centerLng} address=${confirmed.address}',
      );
      return confirmed.signed == true ? null : '已提交，服务端尚未确认签到状态';
    } catch (e) {
      Log.w('位置签到失败：${e is RainException ? '${e.message}(code=${e.code})' : e}');
      return e is RainException ? e.message : '$e';
    } finally {
      locationBusy = false;
      _safeNotify();
    }
  }

  // ---------- 答题 ----------

  Future<String?> submit(QuizItem item, {bool automatic = false}) async {
    final draft = item.draft;
    final problem = item.problem;
    final validation = draft.validate(problem);
    if (validation != null) return validation;
    try {
      final expired = item.expired;
      if (expired && item.openDtMs == null) {
        // 没有 dt 就没法走补交接口，退回普通提交（服务端能收就收）。
        await quiz_api.submitAnswer(
          http,
          uid: user.uid,
          bearer: credential.bearer,
          problem: problem,
          draft: draft,
        );
      } else if (expired) {
        await quiz_api.submitAnswerRetry(
          http,
          uid: user.uid,
          bearer: credential.bearer,
          problem: problem,
          draft: draft,
          openDtMs: item.openDtMs!,
        );
      } else {
        await quiz_api.submitAnswer(
          http,
          uid: user.uid,
          bearer: credential.bearer,
          problem: problem,
          draft: draft,
        );
      }
      // 补交接口有时会返回 code=0 但服务端没有真正记录（过期/未开启补交）。
      // 重新拉一次课件看这道题的 result 是否出现；没出现就不能标记“已提交”，
      // 否则界面会被锁成已提交，用户连手动重试都做不了。
      if (expired) {
        final verified = await _verifyAnswerRecorded(problem.problemId);
        if (verified == false) {
          notice = '补交请求已返回，但服务端还没有记录这道题；已保留为未提交，可手动重试';
          _safeNotify();
          return '补交未生效（服务端无记录），已保留为未提交';
        }
      }
      final current = _items[problem.problemId];
      if (current != null) {
        _items[problem.problemId] = current.copyWith(submitted: true, submittedViaRetry: expired);
      }
      if (_autoSubmitProblemId == problem.problemId) {
        _clearAutoSubmit(notify: false);
      }
      _scheduleCacheSave();
      notice = automatic ? '已自动提交第 ${item.pageNumber} 页答案' : '第 ${item.pageNumber} 页答案已提交';
      _safeNotify();
      return null;
    } catch (e) {
      return e is RainException ? e.message : '$e';
    }
  }

  /// 提交后回查服务端课件：result 非空才算真的记录上了。
  /// 返回 false=服务端还没有记录；true=已有记录；null=查不了（网络/没有课件），按成功处理。
  Future<bool?> _verifyAnswerRecorded(String problemId) async {
    final pid = presentation?.presentationId;
    if (pid == null || pid.isEmpty) return null;
    try {
      final fresh = await fetchLivePresentation(
        http,
        uid: user.uid,
        bearer: credential.bearer,
        presentationId: pid,
      );
      for (final slide in fresh.slides) {
        final p = slide.problem;
        if (p != null && p.problemId == problemId) return p.hasResult;
      }
      return null;
    } catch (e) {
      Log.w('提交后核验失败：$e');
      return null;
    }
  }

  /// 手动“重新提交”：把本地已提交标记撤掉，让用户能再试一次。
  void markUnsubmitted(String problemId) {
    final item = _items[problemId];
    if (item == null) return;
    _items[problemId] = item.copyWith(submitted: false, submittedViaRetry: false);
    _scheduleCacheSave();
    _safeNotify();
  }

  /// 提前分析：题目是否开放都可以调用，结果缓存到题目上。
  Future<AiSuggestion> analyze(
    QuizItem item, {
    AiConfig? configOverride,
    bool attachImage = false,
  }) async {
    final config = configOverride ?? AiConfig.load();
    String? imageBase64;
    if ((configOverride?.attachSlideImage ?? config.attachSlideImage) && item.slideImage != null) {
      imageBase64 = await _downloadSlideAsJpeg(item.slideImage!);
    }
    final suggestion = await AiClient.analyze(
      config: config,
      problem: item.problem,
      imageBase64: imageBase64,
    );
    final current = _items[item.problem.problemId];
    if (current != null) {
      _items[item.problem.problemId] = current.copyWith(aiSuggestion: suggestion);
      if ((configOverride?.autoFill ?? config.autoFill) && suggestion.usable) {
        _items[item.problem.problemId] = current.copyWith(
          aiSuggestion: suggestion,
          draft: suggestion.toDraft(currentBlanks: current.draft.blanks),
          fillEpoch: current.fillEpoch + 1,
        );
      }
      _scheduleCacheSave();
    }
    _safeNotify();
    return suggestion;
  }

  /// 批量提前分析：只处理还没有缓存结果的题目，逐题串行以免触发限流。
  Future<void> prefetchAll({AiConfig? configOverride}) async {
    if (prefetching) return;
    final config = configOverride ?? AiConfig.load();
    if (!config.configured) {
      notice = '请先在设置里配置 AI';
      _safeNotify();
      return;
    }
    final pending =
        items.where((e) => e.aiSuggestion == null && !e.submitted).toList();
    if (pending.isEmpty) {
      notice = '所有题目都已经有 AI 缓存';
      _safeNotify();
      return;
    }
    prefetching = true;
    prefetchDone = 0;
    prefetchTotal = pending.length;
    _prefetchCancelled = false;
    _safeNotify();
    for (final item in pending) {
      if (_disposed || _prefetchCancelled) break;
      try {
        await analyze(item, configOverride: config);
      } catch (e) {
        notice = '第 ${item.pageNumber} 页分析失败：${e is RainException ? e.message : e}';
        _safeNotify();
      }
      prefetchDone++;
      _safeNotify();
    }
    prefetching = false;
    _safeNotify();
  }

  void cancelPrefetch() {
    _prefetchCancelled = true;
    prefetching = false;
    _safeNotify();
  }

  // ---------- 自动提交（队列串行，避免并发时漏题） ----------

  /// 待处理的题目 ID 队列。老师连续开题时事件是一条条推送的，
  /// 如果上一题还在分析/提交，后面的题必须排队而不是丢弃。
  final List<String> _autoSubmitQueue = [];
  final Set<String> _autoSubmitQueued = {};
  final Map<String, int> _autoSubmitAttempts = {};
  bool _autoSubmitDraining = false;

  static const int _maxAutoSubmitAttempts = 2;

  /// 题目开放时调用：进队列，串行处理。
  void _maybeAutoSubmit(QuizItem item) {
    final config = AiConfig.load();
    if (!config.autoSubmitEnabled) return;
    if (item.submitted) return;
    final id = item.problem.problemId;
    if (_autoSubmitQueued.contains(id)) return;
    if ((_autoSubmitAttempts[id] ?? 0) >= _maxAutoSubmitAttempts) return;
    _autoSubmitQueued.add(id);
    _autoSubmitQueue.add(id);
    Log.i('自动提交入队 page=${item.pageNumber} 队列=${_autoSubmitQueue.length}');
    unawaited(_drainAutoSubmitQueue());
  }

  /// 课件加载完之后补一次：开题事件比课件先到，当时还没有题目对象。
  void _autoSubmitUnlocked() {
    final config = AiConfig.load();
    if (!config.autoSubmitEnabled) return;
    for (final item in _items.values.toList()) {
      if (!item.unlocked || item.submitted) continue;
      _maybeAutoSubmit(item);
    }
  }

  Future<void> _drainAutoSubmitQueue() async {
    if (_autoSubmitDraining) return;
    _autoSubmitDraining = true;
    try {
      while (_autoSubmitQueue.isNotEmpty) {
        if (_disposed) break;
        final id = _autoSubmitQueue.removeAt(0);
        _autoSubmitQueued.remove(id);
        final item = _items[id];
        if (item == null || item.submitted) continue;
        _autoSubmitAttempts[id] = (_autoSubmitAttempts[id] ?? 0) + 1;
        final ok = await _runAutoSubmit(item);
        if (!ok && (_autoSubmitAttempts[id] ?? 0) < _maxAutoSubmitAttempts) {
          Log.w('自动提交失败，稍后重试 page=${item.pageNumber}');
          await Future<void>.delayed(const Duration(seconds: 2));
          _autoSubmitQueued.add(id);
          _autoSubmitQueue.add(id);
        }
      }
    } finally {
      _autoSubmitDraining = false;
      _safeNotify();
    }
  }

  /// 单题自动提交：按需分析 →（可选延时）→ 提交。返回是否成功。
  Future<bool> _runAutoSubmit(QuizItem item) async {
    final config = AiConfig.load();
    if (!config.autoSubmitEnabled) return false;

    var suggestion = item.aiSuggestion;
    if (suggestion == null) {
      if (!config.configured) {
        notice = '第 ${item.pageNumber} 页开题了，但没有配置 AI，无法自动提交';
        Log.w('自动提交跳过 page=${item.pageNumber}：未配置 AI');
        _safeNotify();
        return false;
      }
      Log.i('自动提交前先分析 page=${item.pageNumber}');
      try {
        suggestion = await analyze(item, configOverride: config);
      } catch (e) {
        notice = '第 ${item.pageNumber} 页自动分析失败：${e is RainException ? e.message : e}';
        Log.w('自动分析失败 page=${item.pageNumber}：$e');
        _safeNotify();
        return false;
      }
    }
    if (!suggestion.usable) {
      notice = '第 ${item.pageNumber} 页 AI 没给出可用答案（${suggestion.status}），未自动提交';
      _safeNotify();
      return false;
    }

    final latest = _items[item.problem.problemId] ?? item;
    final delay = config.effectiveDelaySeconds;
    if (delay > 0) {
      await _countdownBeforeSubmit(latest, delay);
      if (_disposed) return false;
    }
    final current = _items[item.problem.problemId] ?? latest;
    final error = await _performAutoSubmit(current, suggestion);
    return error == null;
  }

  /// 提交前倒计时，期间界面可取消。
  Future<void> _countdownBeforeSubmit(QuizItem item, int delay) async {
    _clearAutoSubmit(notify: false);
    _autoSubmitProblemId = item.problem.problemId;
    _autoSubmitDueMs = DateTime.now().add(Duration(seconds: delay)).millisecondsSinceEpoch;
    notice = '第 ${item.pageNumber} 页已开放，${delay} 秒后自动提交（可取消）';
    _safeNotify();
    for (var i = 0; i < delay; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (_disposed || _autoSubmitProblemId != item.problem.problemId) return;
      _safeNotify();
    }
    _autoSubmitProblemId = null;
    _autoSubmitDueMs = null;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
  }

  Future<String?> _performAutoSubmit(QuizItem item, AiSuggestion? suggestion) async {
    if (suggestion == null || !suggestion.usable) return '没有可用的 AI 答案';
    final draft = suggestion.toDraft(currentBlanks: item.draft.blanks);
    final current = _items[item.problem.problemId] ?? item;
    _items[item.problem.problemId] = current.copyWith(draft: draft, fillEpoch: current.fillEpoch + 1);
    _safeNotify();
    final refreshed = _items[item.problem.problemId] ?? item;
    final result = await submit(refreshed, automatic: true);
    Log.i('自动提交 page=${item.pageNumber} result=${result ?? 'ok'}');
    if (result == null) unawaited(_syncSubmittedToOthers(refreshed, draft));
    return result;
  }

  /// 自动提交成功后，把同一题同步给本机其它账号（与手动提交后的同步一致）。
  Future<void> _syncSubmittedToOthers(QuizItem item, AnswerDraft draft) async {
    try {
      final settings = SyncSettings.load(user);
      if (!settings.syncAnswer) return;
      final targets = settings.targets(user, AccountStore.instance.othersOn(user.server));
      if (targets.isEmpty) {
        Log.w('自动提交同步：没有目标账号');
        return;
      }
      Log.i('自动提交同步：目标 ${targets.length} 个账号');
      final results = await SyncRunner.syncAnswer(
        targets: targets,
        item: item,
        draft: draft,
        lessonId: lessonId,
        settings: settings,
      );
      final ok = results.where((e) => e.ok).length;
      notice = '已自动提交；同步答题：成功 $ok / ${results.length}';
      _safeNotify();
    } catch (e) {
      Log.w('自动提交同步失败：$e');
    }
  }

  /// 兼容旧题：把已经缓存的 AI 结果填入草稿。
  void fillAiDraft(QuizItem item) {
    final suggestion = item.aiSuggestion;
    if (suggestion == null || !suggestion.usable) return;
    final current = _items[item.problem.problemId];
    if (current == null) return;
    _items[item.problem.problemId] = current.copyWith(
      draft: suggestion.toDraft(currentBlanks: current.draft.blanks),
      fillEpoch: current.fillEpoch + 1,
    );
    _safeNotify();
  }

  Future<String?> _downloadSlideAsJpeg(String url) async {
    try {
      final bytes = await http.bytes(url);
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return null;
      final resized = decoded.width > 1280
          ? img.copyResize(decoded, width: 1280, interpolation: img.Interpolation.linear)
          : decoded;
      return base64Encode(img.encodeJpg(resized, quality: 82));
    } catch (_) {
      return null;
    }
  }

  Future<void> leave() async {
    final socket = _socket;
    _socket = null;
    _reconnectTimer?.cancel();
    await socket?.dispose();
  }
}
