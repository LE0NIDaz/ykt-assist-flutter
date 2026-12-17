import 'dart:convert';

import '../api/lesson.dart';
import '../core/http.dart';
import '../core/prefs.dart';
import '../models/credential.dart';
import '../models/quiz.dart';
import '../models/presentation.dart';
import '../models/user.dart';
import 'credentials.dart';
import 'ai.dart';
import '../core/log.dart';

/// 同步偏好按账号保存，默认全部关闭。
class SyncSettings {
  SyncSettings({
    this.syncCheckin = false,
    this.syncAnswer = false,
    this.autoEnter = false,
    this.autoEnterSeconds = 60,
    this.qrMode = 'local',
    this.syncLocation = false,
    this.allOthers = true,
    this.selected = const <String>{},
    this.resultCard = false,
    this.independentSubjective = false,
  });

  bool syncCheckin;
  bool syncAnswer;

  /// 定时刷新课程列表，发现开课就自动进班（仅 App 在前台时生效）。
  bool autoEnter;
  int autoEnterSeconds;

  /// 扫码后的默认动作：local=仅本机；local-all=本机全部并发；cloud=上传云端。
  String qrMode;
  bool syncLocation;

  /// 未手动修改过范围时，包含同服务器所有其他账号（含后来新增的）。
  bool allOthers;
  final Set<String> selected;
  bool resultCard;
  bool independentSubjective;

  static String _key(RainUser user) => 'sync:${user.server.storageKey}/${user.uid}';

  static SyncSettings load(RainUser user) {
    final raw = Prefs.getString(_key(user));
    if (raw == null || raw.isEmpty) return SyncSettings();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return SyncSettings();
      final selected = <String>{};
      final rawSelected = decoded['selected'];
      if (rawSelected is List) {
        for (final item in rawSelected) {
          selected.add(item.toString());
        }
      }
      return SyncSettings(
        syncCheckin: decoded['syncCheckin'] == true,
        syncAnswer: decoded['syncAnswer'] == true,
        autoEnter: decoded['autoEnter'] == true,
        qrMode: ['local', 'local-all', 'cloud'].contains(decoded['qrMode'])
            ? decoded['qrMode'] as String
            : 'local',
        autoEnterSeconds: (decoded['autoEnterSeconds'] is num)
            ? (decoded['autoEnterSeconds'] as num).toInt().clamp(15, 600)
            : 60,
        syncLocation: decoded['syncLocation'] == true,
        allOthers: decoded['allOthers'] != false,
        selected: selected,
        resultCard: decoded['resultCard'] == true,
        independentSubjective: decoded['independentSubjective'] == true,
      );
    } catch (_) {
      return SyncSettings();
    }
  }

  Future<void> save(RainUser user) async {
    await Prefs.setString(
      _key(user),
      jsonEncode({
        'syncCheckin': syncCheckin,
        'syncAnswer': syncAnswer,
        'autoEnter': autoEnter,
        'qrMode': qrMode,
        'autoEnterSeconds': autoEnterSeconds,
        'syncLocation': syncLocation,
        'allOthers': allOthers,
        'selected': selected.toList(),
        'resultCard': resultCard,
        'independentSubjective': independentSubjective,
      }),
    );
  }

  List<RainUser> targets(RainUser current, List<RainUser> others) {
    if (allOthers) return others;
    return others.where((e) => selected.contains(e.storageId)).toList();
  }
}

class SyncOutcome {
  SyncOutcome({required this.user, required this.ok, required this.message, this.reusedCredential = false});

  final RainUser user;
  final bool ok;
  final String message;
  final bool reusedCredential;
}

/// 逐账号串行执行，任意账号失败不影响后续账号。
class SyncRunner {
  /// 同步签到入课：优先复用本机凭证，没有凭证才调用 checkin。
  static Future<List<SyncOutcome>> syncCheckin({
    required RainUser current,
    required List<RainUser> targets,
    required String lessonId,
    String? lessonName,
  }) async {
    final results = <SyncOutcome>[];
    for (final user in targets) {
      try {
        final existing = await CredentialStore.get(user.server, user.uid, lessonId);
        if (existing != null) {
          results.add(SyncOutcome(
            user: user,
            ok: true,
            message: '已复用本机课堂凭证',
            reusedCredential: true,
          ));
          continue;
        }
        final http = await RainHttp.forUser(user.server, user.uid);
        final checkin = await checkinFor(http, user, lessonId, lessonName);
        await CredentialStore.save(checkin);
        results.add(SyncOutcome(user: user, ok: true, message: '签到成功'));
      } catch (e) {
        results.add(SyncOutcome(user: user, ok: false, message: e.toString()));
      }
    }
    return results;
  }

  /// 本地多账号并发版：所有账号同时换票签到，避免串行拖过 8 秒窗口。
  static Future<List<SyncOutcome>> syncQrConcurrent({
    required List<RainUser> targets,
    required String lessonId,
    required String qrContent,
    String? lessonName,
  }) async {
    Future<SyncOutcome> runOne(RainUser user) async {
      try {
        final http = await RainHttp.forUser(user.server, user.uid);
        final ticket = await verifyQrTicket(http, uid: user.uid, qrContent: qrContent);
        final result = await checkinLesson(
          http,
          uid: user.uid,
          lessonId: lessonId,
          ticket: ticket,
        );
        await CredentialStore.save(ClassroomCredential(
          server: user.server,
          uid: user.uid,
          lessonId: lessonId,
          bearer: result.bearer,
          lessonToken: result.lessonToken,
          lessonName: lessonName,
          courseName: lessonName,
          savedAt: DateTime.now().millisecondsSinceEpoch,
        ));
        Log.i('二维码并发[${user.uid}] 成功');
        return SyncOutcome(user: user, ok: true, message: '二维码签到成功');
      } catch (e) {
        Log.w('二维码并发[${user.uid}] 失败：$e');
        return SyncOutcome(user: user, ok: false, message: e.toString());
      }
    }

    return Future.wait(targets.map(runOne));
  }

  /// 本地多账号「一人扫码全签」：同一份二维码原文，各账号用自己的会话换票并签到。
  static Future<List<SyncOutcome>> syncQr({
    required RainUser current,
    required List<RainUser> targets,
    required String lessonId,
    required String qrContent,
    String? lessonName,
  }) async {
    final results = <SyncOutcome>[];
    for (final user in targets) {
      try {
        final http = await RainHttp.forUser(user.server, user.uid);
        Log.i('二维码同步[${user.uid}] 换票中');
        final ticket = await verifyQrTicket(http, uid: user.uid, qrContent: qrContent);
        final result = await checkinLesson(
          http,
          uid: user.uid,
          lessonId: lessonId,
          ticket: ticket,
        );
        final credential = ClassroomCredential(
          server: user.server,
          uid: user.uid,
          lessonId: lessonId,
          bearer: result.bearer,
          lessonToken: result.lessonToken,
          lessonName: lessonName,
          courseName: lessonName,
          savedAt: DateTime.now().millisecondsSinceEpoch,
        );
        await CredentialStore.save(credential);
        Log.i('二维码同步[${user.uid}] 成功');
        results.add(SyncOutcome(user: user, ok: true, message: '二维码签到成功'));
      } catch (e) {
        Log.w('二维码同步[${user.uid}] 失败：$e');
        results.add(SyncOutcome(user: user, ok: false, message: e.toString()));
      }
    }
    return results;
  }

  static Future<ClassroomCredential> checkinFor(
    RainHttp http,
    RainUser user,
    String lessonId,
    String? lessonName,
  ) async {
    // 避免循环依赖，这里内联调用 A13 的最小实现。
    // 先用 source 21（来源显示正常）；动态码课堂 50070 时退回 91 免扫码。
    var result = await http.json(
      '/api/v3/lesson/checkin',
      method: 'POST',
      uid: user.uid,
      body: {'source': 21, 'lessonId': lessonId, 'joinIfNotIn': true},
    );
    if (result.code == 50070) {
      result = await http.json(
        '/api/v3/lesson/checkin',
        method: 'POST',
        uid: user.uid,
        body: {'source': 91, 'lessonId': lessonId, 'joinIfNotIn': true},
      );
    }
    if (!result.ok) {
      throw Exception(result.message ?? '入课失败（code ${result.code}）');
    }
    final token = (result.dataMap['lessonToken'] ?? '').toString();
    final bearer = result.headers['set-auth']?.first ?? '';
    if (token.isEmpty || bearer.isEmpty) {
      throw Exception('入课响应缺少课堂凭证');
    }
    return ClassroomCredential(
      server: user.server,
      uid: user.uid,
      lessonId: lessonId,
      bearer: bearer,
      lessonToken: token,
      lessonName: lessonName,
      savedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// 同步提交答案：每个账号使用自己的会话与课堂凭证，不自动签到。
  static Future<List<SyncOutcome>> syncAnswer({
    required List<RainUser> targets,
    required QuizItem item,
    required AnswerDraft draft,
    required String lessonId,
    required SyncSettings settings,
  }) async {
    final results = <SyncOutcome>[];
    final aiConfig = AiConfig.load();
    final needVariants = settings.independentSubjective &&
        item.problem.problemType == ProblemType.subjective &&
        draft.text.trim().isNotEmpty &&
        aiConfig.configured &&
        targets.length > 0;
    if (needVariants) {
      Log.i('同步答题：主观题将为 ${targets.length} 个账号分别生成不同答案');
    }

    for (final user in targets) {
      try {
        final http = await RainHttp.forUser(user.server, user.uid);

        // 1) 没有课堂凭证（没进过课 / 凭证被清）：先自动签到入课拿凭证
        var credential = await CredentialStore.get(user.server, user.uid, lessonId);
        if (credential == null) {
          Log.i('同步答题[${user.uid}] 没有课堂凭证，先自动签到入课');
          try {
            credential = await checkinFor(http, user, lessonId, null);
            await CredentialStore.save(credential);
            Log.i('同步答题[${user.uid}] 自动入课成功，拿到凭证');
          } catch (e) {
            Log.w('同步答题[${user.uid}] 自动入课失败：$e');
            results.add(SyncOutcome(
              user: user,
              ok: false,
              message: '没有课堂凭证，自动签到也失败：$e',
            ));
            continue;
          }
        }

        // 2) 主观题：每个账号用不同措辞，避免几份答案一字不差
        var draftForUser = draft;
        if (needVariants) {
          try {
            final variant = await AiClient.paraphrase(
              aiConfig,
              draft.text,
              seed: user.uid.hashCode,
            );
            if (variant.isNotEmpty) {
              draftForUser = AnswerDraft(
                optionKeys: draft.optionKeys,
                blanks: draft.blanks,
                text: variant,
                images: draft.images,
              );
              Log.i('同步答题[${user.uid}] 已生成不同版本（${variant.length} 字）');
            }
          } catch (e) {
            Log.w('同步答题[${user.uid}] 改写失败，用原文：$e');
          }
        }

        // 3) 提交；凭证过期（50000 UNAUTHENTICATED）时重新入课再试一次
        Future<void> submitOnce(ClassroomCredential cred) async {
          if (item.openDtMs != null && item.shouldRetry) {
            await submitAnswerRetryFor(http, user, cred, item, draftForUser);
          } else {
            await submitAnswerFor(http, user, cred, item, draftForUser);
          }
        }

        try {
          await submitOnce(credential);
        } catch (e) {
          final msg = e.toString();
          final credentialInvalid = msg.contains('50000') || msg.contains('UNAUTHENTICATED');
          if (!credentialInvalid) rethrow;
          Log.i('同步答题[${user.uid}] 凭证失效，重新入课后重试');
          credential = await checkinFor(http, user, lessonId, null);
          await CredentialStore.save(credential);
          await submitOnce(credential);
        }

        Log.i('同步答题[${user.uid}] 提交成功');
        results.add(SyncOutcome(user: user, ok: true, message: '提交成功'));
      } catch (e) {
        Log.w('同步答题[${user.uid}] 失败：$e');
        results.add(SyncOutcome(user: user, ok: false, message: e.toString()));
      }
    }
    return results;
  }

  static Future<void> submitAnswerFor(
    RainHttp http,
    RainUser user,
    ClassroomCredential credential,
    QuizItem item,
    AnswerDraft draft,
  ) async {
    final validation = draft.validate(item.problem);
    if (validation != null) throw Exception(validation);
    final result = await http.json(
      '/api/v3/lesson/problem/answer',
      method: 'POST',
      uid: user.uid,
      bearer: credential.bearer,
      body: {
        'problemId': item.problem.problemId,
        'dt': DateTime.now().millisecondsSinceEpoch,
        'problemType': item.problem.problemType,
        'result': draft.toResult(item.problem),
      },
    );
    if (!result.ok) {
      throw Exception(result.message ?? '提交失败（code ${result.code}）');
    }
  }

  static Future<void> submitAnswerRetryFor(
    RainHttp http,
    RainUser user,
    ClassroomCredential credential,
    QuizItem item,
    AnswerDraft draft,
  ) async {
    final dt = item.openDtMs;
    if (dt == null) throw Exception('缺少题目开放时间，无法补交');
    final validation = draft.validate(item.problem);
    if (validation != null) throw Exception(validation);
    final result = await http.json(
      '/api/v3/lesson/problem/retry',
      method: 'POST',
      uid: user.uid,
      bearer: credential.bearer,
      body: {
        'problems': [
          {
            'problemId': item.problem.problemId,
            'dt': dt,
            'problemType': item.problem.problemType,
            'result': draft.toResult(item.problem),
            'retry_times': null,
          }
        ]
      },
    );
    if (!result.ok) {
      throw Exception(result.message ?? '补交失败（code ${result.code}）');
    }
  }
}
