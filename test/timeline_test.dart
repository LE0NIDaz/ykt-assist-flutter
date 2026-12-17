import 'package:flutter_test/flutter_test.dart';
import 'package:ykt_assist/models/timeline.dart';

List<Map<String, dynamic>> _hello() => [
      {'type': 'event', 'code': 'LESSON_START', 'dt': 1796231932645},
      {'type': 'slide', 'pres': 'pres-A', 'si': 1},
      {'type': 'slide', 'pres': 'pres-A', 'si': 3},
      {'type': 'problem', 'prob': 'p1', 'pres': 'pres-A', 'si': 2, 'dt': 1796231994363, 'limit': -1},
      {'type': 'event', 'code': 'SHOW_FINISH'},
    ];

void main() {
  group('timeline：课件恢复', () {
    test('从最后一条 slide 取课件 ID', () {
      expect(presFromTimeline(_hello()), 'pres-A');
    });

    test('取最后停留的页码', () {
      expect(lastSlideNumber(_hello()), 3);
    });

    test('没有 slide 事件时返回 null（不要瞎猜）', () {
      final timeline = [
        {'type': 'event', 'code': 'LESSON_START'},
        {'type': 'problem', 'prob': 'p1'},
      ];
      expect(presFromTimeline(timeline), isNull);
      expect(lastSlideNumber(timeline), isNull);
    });

    test('slide 事件缺 pres 时跳过，继续往前找', () {
      final timeline = [
        {'type': 'slide', 'pres': 'pres-B', 'si': 2},
        {'type': 'slide', 'pres': '', 'si': 4},
      ];
      expect(presFromTimeline(timeline), 'pres-B');
      expect(lastSlideNumber(timeline), 4);
    });

    test('页码是字符串也能解析', () {
      final timeline = [
        {'type': 'slide', 'pres': 'p', 'si': '7'},
      ];
      expect(lastSlideNumber(timeline), 7);
    });
  });

  group('timeline：题目事件', () {
    test('解析出开放过的题目与时限', () {
      final problems = problemsFromTimeline(_hello());
      expect(problems.length, 1);
      expect(problems.first.problemId, 'p1');
      expect(problems.first.limitSeconds, -1);
      expect(problems.first.dtMs, 1796231994363);
    });

    test('缺 prob 的题目事件被忽略', () {
      final problems = problemsFromTimeline([
        {'type': 'problem', 'si': 2},
        {'type': 'problem', 'prob': '', 'si': 3},
      ]);
      expect(problems, isEmpty);
    });

    test('数字字符串的 dt 也能解析', () {
      final problems = problemsFromTimeline([
        {'type': 'problem', 'prob': 'p2', 'dt': '1796231994363', 'limit': '60'},
      ]);
      expect(problems.single.dtMs, 1796231994363);
      expect(problems.single.limitSeconds, 60);
    });
  });
}
