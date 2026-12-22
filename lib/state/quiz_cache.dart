import 'dart:convert';

import '../core/prefs.dart';
import '../core/servers.dart';
import '../models/quiz.dart';

/// 课堂答题缓存：AI 分析结果、草稿、已提交标记。
///
/// 之前这些都只活在 `ClassroomController` 里，退出课堂页就全丢，
/// 再进来要重新分析一遍。现在按「服务器 / 账号 / 课堂」持久化，
/// 课堂结束时清掉。
class QuizCache {
  QuizCache._();

  static String _key(RainServer server, String uid, String lessonId) =>
      'quizcache:${server.storageKey}/$uid/$lessonId';

  /// 读取缓存的原始 JSON（problemId -> 字段）。
  static Map<String, dynamic> load(RainServer server, String uid, String lessonId) {
    final raw = Prefs.getString(_key(server, uid, lessonId));
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : const {};
    } catch (_) {
      return const {};
    }
  }

  static Future<void> save(
    RainServer server,
    String uid,
    String lessonId,
    Map<String, QuizItem> items,
  ) async {
    final payload = <String, dynamic>{};
    for (final entry in items.entries) {
      final item = entry.value;
      final suggestion = item.aiSuggestion;
      final draft = item.draft;
      // 完全没动过的题不用存。
      if (suggestion == null &&
          draft.isEmpty &&
          !item.submitted &&
          !item.unlocked) {
        continue;
      }
      payload[entry.key] = {
        'submitted': item.submitted,
        'viaRetry': item.submittedViaRetry,
        'draft': {
          'keys': draft.optionKeys.toList(),
          'blanks': draft.blanks,
          'text': draft.text,
          'images': draft.images
              .map((e) => {'pic': e.picUrl, 'thumb': e.thumbUrl})
              .toList(),
        },
        if (suggestion != null)
          'ai': {
            'problemId': suggestion.problemId,
            'problemType': suggestion.problemType,
            'status': suggestion.status,
            'optionKeys': suggestion.optionKeys,
            'blankValues': suggestion.blankValues,
            'text': suggestion.text,
            'explanation': suggestion.explanation,
            'confidence': suggestion.confidence,
          },
      };
    }
    await Prefs.setString(_key(server, uid, lessonId), jsonEncode(payload));
  }

  static Future<void> clear(RainServer server, String uid, String lessonId) =>
      Prefs.remove(_key(server, uid, lessonId));

  /// 把缓存应用到刚构建出来的题目上。
  static void apply(dynamic raw, Map<String, QuizItem> items) {
    if (raw is! Map) return;
    raw.forEach((problemId, value) {
      if (value is! Map) return;
      final item = items[problemId.toString()];
      if (item == null) return;

      AnswerDraft draft = item.draft;
      final draftRaw = value['draft'];
      if (draftRaw is Map) {
        final keys = <String>{};
        final rawKeys = draftRaw['keys'];
        if (rawKeys is List) {
          for (final key in rawKeys) {
            keys.add(key.toString());
          }
        }
        final blanks = <String>[];
        final rawBlanks = draftRaw['blanks'];
        if (rawBlanks is List) {
          for (final blank in rawBlanks) {
            blanks.add(blank?.toString() ?? '');
          }
        }
        final images = <AnswerImage>[];
        final rawImages = draftRaw['images'];
        if (rawImages is List) {
          for (final image in rawImages) {
            if (image is! Map) continue;
            final pic = image['pic']?.toString() ?? '';
            if (pic.isEmpty) continue;
            images.add(AnswerImage(
              picUrl: pic,
              thumbUrl: image['thumb']?.toString() ?? pic,
            ));
          }
        }
        draft = AnswerDraft(
          optionKeys: keys,
          blanks: blanks,
          text: (draftRaw['text'] ?? '').toString(),
          images: images,
        );
      }

      AiSuggestion? suggestion = item.aiSuggestion;
      final aiRaw = value['ai'];
      if (aiRaw is Map) {
        final optionKeys = <String>[];
        final rawKeys = aiRaw['optionKeys'];
        if (rawKeys is List) {
          for (final key in rawKeys) {
            optionKeys.add(key.toString());
          }
        }
        final blankValues = <String>[];
        final rawBlanks = aiRaw['blankValues'];
        if (rawBlanks is List) {
          for (final blank in rawBlanks) {
            blankValues.add(blank?.toString() ?? '');
          }
        }
        suggestion = AiSuggestion(
          problemId: (aiRaw['problemId'] ?? problemId).toString(),
          problemType: aiRaw['problemType'] is num
              ? (aiRaw['problemType'] as num).toInt()
              : item.problem.problemType,
          status: (aiRaw['status'] ?? 'uncertain').toString(),
          optionKeys: optionKeys,
          blankValues: blankValues,
          text: (aiRaw['text'] ?? '').toString(),
          explanation: (aiRaw['explanation'] ?? '').toString(),
          confidence: aiRaw['confidence'] is num
              ? (aiRaw['confidence'] as num).toDouble()
              : 0,
        );
      }

      items[problemId.toString()] = item.copyWith(
        draft: draft,
        aiSuggestion: suggestion,
        // 缓存只能“补充”已提交状态，不能把服务端 result 已经确认的已提交改回未提交。
        submitted: item.submitted || value['submitted'] == true,
        submittedViaRetry: item.submittedViaRetry || value['viaRetry'] == true,
      );
    });
  }
}
