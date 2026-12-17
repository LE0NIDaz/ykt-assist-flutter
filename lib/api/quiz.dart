import '../core/errors.dart';
import '../core/http.dart';
import '../models/presentation.dart';
import '../models/quiz.dart';

/// A18：提交课堂答案。dt 使用当前毫秒时间。
Future<void> submitAnswer(
  RainHttp http, {
  required String uid,
  required String bearer,
  required Problem problem,
  required AnswerDraft draft,
}) async {
  final validation = draft.validate(problem);
  if (validation != null) throw RainException(validation);
  final result = await http.json(
    '/api/v3/lesson/problem/answer',
    method: 'POST',
    uid: uid,
    bearer: bearer,
    body: {
      'problemId': problem.problemId,
      'dt': DateTime.now().millisecondsSinceEpoch,
      'problemType': problem.problemType,
      'result': draft.toResult(problem),
    },
  );
  if (!result.ok) {
    throw RainException(result.message ?? '答案提交失败（code ${result.code}）', code: result.code);
  }
}

/// A19：补交答案。必须带题目开放事件的原始 dt。
Future<void> submitAnswerRetry(
  RainHttp http, {
  required String uid,
  required String bearer,
  required Problem problem,
  required AnswerDraft draft,
  required int openDtMs,
}) async {
  final validation = draft.validate(problem);
  if (validation != null) throw RainException(validation);
  final result = await http.json(
    '/api/v3/lesson/problem/retry',
    method: 'POST',
    uid: uid,
    bearer: bearer,
    body: {
      'problems': [
        {
          'problemId': problem.problemId,
          'dt': openDtMs,
          'problemType': problem.problemType,
          'result': draft.toResult(problem),
          'retry_times': null,
        }
      ]
    },
  );
  if (!result.ok) {
    throw RainException(result.message ?? '补交失败（code ${result.code}）', code: result.code);
  }
}
