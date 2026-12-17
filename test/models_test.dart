import 'package:flutter_test/flutter_test.dart';

import 'package:ykt_assist/api/lesson.dart';
import 'package:ykt_assist/core/errors.dart';
import 'package:ykt_assist/core/servers.dart';
import 'package:ykt_assist/models/location.dart';
import 'package:ykt_assist/models/presentation.dart';
import 'package:ykt_assist/models/quiz.dart';

void main() {
  group('课堂 ID 校验', () {
    test('常见的 10 位以内 ID 通过', () {
      expect(isValidLessonId('12345'), isTrue);
      expect(isValidLessonId('1234567890'), isTrue);
    });

    test('长江雨课堂的超长 ID 也要通过', () {
      expect(isValidLessonId('12345678901234'), isTrue);
      expect(isValidLessonId('1732876543210987654'), isTrue);
    });

    test('非数字、空值、全零被拒绝', () {
      expect(isValidLessonId(''), isFalse);
      expect(isValidLessonId('abc123'), isFalse);
      expect(isValidLessonId('123 456'), isFalse);
      expect(isValidLessonId('0000'), isFalse);
      expect(isValidLessonId('https://x.cn/lesson/1'), isFalse);
    });
  });

  group('服务地址', () {
    test('四个服务都有 HTTPS 与 WSS 地址', () {
      for (final server in RainServer.values) {
        expect(server.baseUrl.startsWith('https://'), isTrue);
        expect(server.wsUrl.startsWith('wss://'), isTrue);
      }
    });

    test('storageKey 可以还原服务', () {
      for (final server in RainServer.values) {
        expect(RainServer.fromStorageKey(server.storageKey), server);
      }
    });
  });

  group('答案序列化', () {
    Problem single() => Problem(
          problemId: 'p1',
          problemType: ProblemType.single,
          body: '题干',
          options: [
            ProblemOption(key: 'A', value: '甲'),
            ProblemOption(key: 'B', value: '乙'),
          ],
        );

    test('单选按选项顺序输出 key 数组', () {
      final draft = AnswerDraft(optionKeys: {'B'});
      expect(draft.toResult(single()), ['B']);
      expect(draft.validate(single()), isNull);
    });

    test('单选给了两个选项时校验失败', () {
      final draft = AnswerDraft(optionKeys: {'A', 'B'});
      expect(draft.validate(single()), isNotNull);
    });

    test('空草稿不能提交', () {
      expect(AnswerDraft().validate(single()), isNotNull);
    });

    test('填空题按空位顺序输出字符串数组', () {
      final problem = Problem(
        problemId: 'p2',
        problemType: ProblemType.blank,
        body: '填空',
        blanks: [ProblemBlank(number: 1), ProblemBlank(number: 2)],
      );
      final draft = AnswerDraft(blanks: ['甲', ' 乙 ']);
      expect(draft.toResult(problem), ['甲', '乙']);
      expect(draft.validate(problem), isNull);
    });

    test('主观题输出 content / pics / videos', () {
      final problem = Problem(problemId: 'p3', problemType: ProblemType.subjective, body: '主观');
      final draft = AnswerDraft(
        text: '作答',
        images: [AnswerImage(picUrl: 'https://x/1.jpg', thumbUrl: 'https://x/1.jpg')],
      );
      final result = draft.toResult(problem) as Map<String, dynamic>;
      expect(result['content'], '作答');
      expect((result['pics'] as List).length, 1);
      expect(result['videos'], isEmpty);
    });

    test('投票题受 pollingCount 限制', () {
      final problem = Problem(
        problemId: 'p4',
        problemType: ProblemType.vote,
        body: '投票',
        pollingCount: 1,
        options: [
          ProblemOption(key: 'A', value: '甲'),
          ProblemOption(key: 'B', value: '乙'),
        ],
      );
      expect(problem.maxSelectable, 1);
      expect(AnswerDraft(optionKeys: {'A', 'B'}).validate(problem), isNotNull);
    });
  });

  group('坐标', () {
    test('随机点落在半径内（六位小数后仍成立）', () {
      const lat = 31.2304;
      const lng = 121.4737;
      for (var i = 0; i < 50; i++) {
        final point = randomPointWithin(lat, lng, 50);
        final distance = distanceInMeters(lat, lng, point.lat, point.lng);
        expect(distance, lessThanOrEqualTo(50.5));
        expect(isFiniteCoordinate(point.lat, point.lng), isTrue);
      }
    });

    test('坐标输入校验', () {
      expect(validateCoordinateInput('31.2', '121.4'), isNull);
      expect(validateCoordinateInput('91', '121'), isNotNull);
      expect(validateCoordinateInput('abc', '121'), isNotNull);
    });

    test('非有限值被拒绝', () {
      expect(isFiniteCoordinate(double.nan, 0), isFalse);
      expect(isFiniteCoordinate(0, double.infinity), isFalse);
    });
  });

  group('时间戳归一', () {
    test('秒与毫秒都转成毫秒', () {
      expect(normalizeEpochMs(1700000000), 1700000000000);
      expect(normalizeEpochMs(1700000000000), 1700000000000);
      expect(normalizeEpochMs('1700000000'), 1700000000000);
      expect(normalizeEpochMs(null), isNull);
      expect(normalizeEpochMs(0), isNull);
    });
  });
}
