import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ykt_assist/core/prefs.dart';
import 'package:ykt_assist/core/servers.dart';
import 'package:ykt_assist/models/presentation.dart';
import 'package:ykt_assist/models/quiz.dart';
import 'package:ykt_assist/state/quiz_cache.dart';

Problem _problem() => Problem(
      problemId: 'p1',
      problemType: ProblemType.single,
      body: '题干',
      options: [
        ProblemOption(key: 'A', value: '甲'),
        ProblemOption(key: 'B', value: '乙'),
      ],
    );

QuizItem _freshItem() => QuizItem(problem: _problem(), pageNumber: 4);

AiSuggestion _suggestion(List<String> keys) => AiSuggestion(
      problemId: 'p1',
      problemType: ProblemType.single,
      status: 'answered',
      optionKeys: keys,
      blankValues: const [],
      text: '',
      explanation: '因为乙',
      confidence: 0.9,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.init();
  });

  test('AI 结果、草稿、已提交状态可以跨会话恢复', () async {
    final item = _freshItem()
      ..aiSuggestion = _suggestion(const ['B'])
      ..draft = AnswerDraft(optionKeys: const {'B'}, text: '备注')
      ..submitted = true;

    await QuizCache.save(RainServer.yuketang, 'u1', 'lesson1', {'p1': item});

    final restored = <String, QuizItem>{'p1': _freshItem()};
    QuizCache.apply(
      QuizCache.load(RainServer.yuketang, 'u1', 'lesson1'),
      restored,
    );

    final got = restored['p1']!;
    expect(got.submitted, isTrue);
    expect(got.aiSuggestion?.optionKeys, ['B']);
    expect(got.aiSuggestion?.explanation, '因为乙');
    expect(got.draft.optionKeys, {'B'});
    expect(got.draft.text, '备注');
  });

  test('不同课堂之间互不影响', () async {
    final item = _freshItem()..aiSuggestion = _suggestion(const ['A']);
    await QuizCache.save(RainServer.yuketang, 'u1', 'lessonA', {'p1': item});

    final other = <String, QuizItem>{'p1': _freshItem()};
    QuizCache.apply(QuizCache.load(RainServer.yuketang, 'u1', 'lessonB'), other);
    expect(other['p1']!.aiSuggestion, isNull);
  });

  test('下课清理后不再恢复', () async {
    final item = _freshItem()..draft = AnswerDraft(text: '写点东西');
    await QuizCache.save(RainServer.yuketang, 'u1', 'lessonC', {'p1': item});
    await QuizCache.clear(RainServer.yuketang, 'u1', 'lessonC');

    final restored = <String, QuizItem>{'p1': _freshItem()};
    QuizCache.apply(
      QuizCache.load(RainServer.yuketang, 'u1', 'lessonC'),
      restored,
    );
    expect(restored['p1']!.draft.text, isEmpty);
  });

  test('缓存损坏时安全忽略', () async {
    await Prefs.setString('quizcache:www.yuketang.cn/u1/lessonD', 'not json');
    final restored = <String, QuizItem>{'p1': _freshItem()};
    QuizCache.apply(
      QuizCache.load(RainServer.yuketang, 'u1', 'lessonD'),
      restored,
    );
    expect(restored['p1']!.draft.text, isEmpty);
  });

  test('Problem 解析 result 非空视为服务端已作答', () {
    final done = Problem.fromJson({'problemId': 'p9', 'problemType': 1, 'body': 'x', 'result': ['A']});
    final open = Problem.fromJson({'problemId': 'p9', 'problemType': 1, 'body': 'x'});
    expect(done?.hasResult, isTrue);
    expect(open?.hasResult, isFalse);
  });

  test('缓存未记录已提交时，不会把服务端 result 的已提交状态覆盖回未提交', () async {
    final unsubmitted = _freshItem()..draft = AnswerDraft(text: '草稿');
    await QuizCache.save(RainServer.yuketang, 'u1', 'lessonR', {'p1': unsubmitted});

    final fromServer = _freshItem()..submitted = true;
    final restored = <String, QuizItem>{'p1': fromServer};
    QuizCache.apply(QuizCache.load(RainServer.yuketang, 'u1', 'lessonR'), restored);
    expect(restored['p1']!.submitted, isTrue);
  });
}
