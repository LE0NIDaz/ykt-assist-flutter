import 'package:flutter_test/flutter_test.dart';
import 'package:ykt_assist/api/courses.dart';
import 'package:ykt_assist/models/course.dart';

void main() {
  group('首页课堂与课程关联', () {
    test('按 courseId 匹配课程信息', () {
      final lessons = [
        OnLesson(courseId: 'c1', lessonId: '1001'),
        OnLesson(courseId: 'c2', lessonId: '1002'),
      ];
      final courses = [
        CourseResource(courseId: 'c1', classroomId: 'r1', courseName: '高等数学', classroomName: '一班'),
      ];
      final result = combineActiveClassrooms(lessons, courses);
      expect(result.length, 2);
      expect(result[0].title, '高等数学');
      expect(result[0].subtitle, '一班');
      // 没有匹配到课程时用课堂 ID 兜底，不能崩。
      expect(result[1].title, '课堂 1002');
      expect(result[1].subtitle, isEmpty);
    });

    test('课程列表为空时全部走兜底标题', () {
      final result = combineActiveClassrooms(
        [OnLesson(courseId: 'c9', lessonId: '77')],
        const [],
      );
      expect(result.single.title, '课堂 77');
    });
  });
}
