import '../core/errors.dart';
import '../core/http.dart';
import '../models/course.dart';
import '../models/feed.dart';
import '../models/presentation.dart';

/// A11：课程资料列表。
Future<List<CourseResource>> fetchCourseList(RainHttp http, String uid) async {
  final result = await http.jsonOk('/v/course_meta/learning_list/', uid: uid);
  final list = result.dataList;
  final courses = <CourseResource>[];
  for (final item in list) {
    if (item is Map) {
      final parsed = CourseResource.fromJson(Map<String, dynamic>.from(item));
      if (parsed != null) courses.add(parsed);
    }
  }
  return courses;
}

/// A12：正在上课的课堂。
Future<List<OnLesson>> fetchOnLessons(RainHttp http, String uid) async {
  final result = await http.jsonOk('/api/v3/classroom/on-lesson', uid: uid);
  final data = result.dataMap;
  final raw = data['onLessonClassrooms'];
  final lessons = <OnLesson>[];
  if (raw is List) {
    for (final item in raw) {
      if (item is Map) {
        final parsed = OnLesson.fromJson(Map<String, dynamic>.from(item));
        if (parsed != null) lessons.add(parsed);
      }
    }
  }
  return lessons;
}

/// 首页卡片：把 A11 与 A12 按 courseId 关联。只发两次请求，不要重复拉课程列表。
Future<List<ActiveClassroom>> fetchActiveClassrooms(RainHttp http, String uid) async {
  final lessons = await fetchOnLessons(http, uid);
  final courses = await fetchCourseList(http, uid).catchError((_) => <CourseResource>[]);
  return combineActiveClassrooms(lessons, courses);
}

/// 纯函数：把两份列表关联起来，便于测试。
List<ActiveClassroom> combineActiveClassrooms(
  List<OnLesson> lessons,
  List<CourseResource> courses,
) {
  final byCourseId = <String, CourseResource>{};
  for (final course in courses) {
    byCourseId[course.courseId] = course;
  }
  return lessons
      .map((item) => ActiveClassroom(onLesson: item, course: byCourseId[item.courseId]))
      .toList();
}

/// 课堂信息（历史课堂 / 动态详情）。
Future<Map<String, dynamic>> fetchLessonInfo(RainHttp http, String uid, String lessonId) async {
  final result = await http.jsonOk(
    '/api/v3/classroom-report/student/lesson-info',
    uid: uid,
    query: {
      'lesson_id': lessonId,
      'front_time': DateTime.now().millisecondsSinceEpoch.toString(),
    },
  );
  final data = result.dataMap;
  final returned = data['lessonId']?.toString();
  if (returned != null && returned.isNotEmpty && returned != lessonId) {
    throw RainException('课堂信息与请求的课堂不一致');
  }
  return data;
}

/// 学生课堂详情（含签到状态与课件摘要）。
Future<LessonReport> fetchLessonReport(RainHttp http, String uid, String lessonId) async {
  try {
    final result = await http.jsonOk(
      '/api/v3/classroom-report/student/detail',
      uid: uid,
      query: {
        'lesson_id': lessonId,
        'front_time': DateTime.now().millisecondsSinceEpoch.toString(),
      },
    );
    return LessonReport.fromJson(result.dataMap, lessonId);
  } on RainException catch (e) {
    // 服务端对这堂课的报告接口自己崩了（常见 getLong(...) must not be null），
    // 多半是这条记录不是雨课堂课堂，或报告还没生成，给出可读的说明。
    if (e.httpStatus != null && e.httpStatus! >= 500) {
      throw RainException(
        '雨课堂没有返回这堂课的报告（HTTP ${e.httpStatus}）。'
        '如果这条记录来自其它平台的课堂，就不会有报告和课件。',
        code: e.code,
        httpStatus: e.httpStatus,
      );
    }
    rethrow;
  }
}

/// 降级方案：student/detail 报 5xx 时，用 lesson-info 拼一份报告。
/// 拿不到签到状态，但通常能拿到课件 ID 列表，至少历史课件还能看。
Future<LessonReport> fetchLessonReportFallback(
  RainHttp http,
  String uid,
  String lessonId,
) async {
  final info = await fetchLessonInfo(http, uid, lessonId);
  final presentations = <LessonPresentationSummary>[];
  final rawList = info['presentation'];
  if (rawList is List) {
    for (final item in rawList) {
      if (item is Map) {
        final parsed = LessonPresentationSummary.fromJson(Map<String, dynamic>.from(item));
        if (parsed != null) presentations.add(parsed);
      }
    }
  }
  if (presentations.isEmpty) {
    final ids = info['presentationIds'];
    if (ids is List) {
      for (var i = 0; i < ids.length; i++) {
        final value = ids[i];
        if (value is Map) {
          final parsed = LessonPresentationSummary.fromJson(Map<String, dynamic>.from(value));
          if (parsed != null) presentations.add(parsed);
        } else {
          final id = value?.toString();
          if (id != null && id.isNotEmpty) {
            presentations.add(LessonPresentationSummary(
              presentationId: id,
              title: '课件 ${i + 1}',
            ));
          }
        }
      }
    }
  }
  return LessonReport(
    lessonId: lessonId,
    lessonName: info['lessonName']?.toString(),
    teacherName: info['teacherName']?.toString(),
    courseName: info['courseName']?.toString(),
    classroomName: info['classroomName']?.toString(),
    startMs: normalizeEpochMs(info['start']),
    endMs: normalizeEpochMs(info['end']),
    presentations: presentations,
  );
}

/// 历史课件：官方课堂报告接口，只用 Cookie，不需要课堂 Bearer。
Future<Presentation> fetchHistoryPresentation(
  RainHttp http,
  String uid, {
  required String lessonId,
  required String presentationId,
}) async {
  final result = await http.json(
    '/api/v3/classroom-report/student/ppt',
    uid: uid,
    query: {'lesson_id': lessonId, 'presentationId': presentationId},
  );
  if (result.code == 403) {
    throw RainException('没有查看该课件的权限', httpStatus: 403);
  }
  if (!result.ok) {
    throw RainException(result.message ?? '课件获取失败（code ${result.code}）', code: result.code);
  }
  final data = result.dataMap;
  final raw = data['slideList'];
  if (raw is! List) throw RainException('课件结构异常（缺少 slideList）');
  final slides = <Slide>[];
  for (var i = 0; i < raw.length; i++) {
    final item = raw[i];
    if (item is! Map) continue;
    final map = Map<String, dynamic>.from(item);
    // 学生只看到 visible 为真值的页面。
    final visible = map['visible'];
    if (visible is bool && !visible) continue;
    slides.add(Slide.fromJson(map, i));
  }
  if (slides.isEmpty) {
    throw RainException('这次课堂没有对当前账号开放的课件页面');
  }
  return Presentation(
    title: (data['title'] ?? '历史课件').toString(),
    width: data['width'] is num ? (data['width'] as num).toDouble() : 1280,
    height: data['height'] is num ? (data['height'] as num).toDouble() : 720,
    slides: slides,
    presentationId: presentationId,
  );
}
