/// A11 返回的课程资料条目。
class CourseResource {
  CourseResource({
    required this.courseId,
    required this.classroomId,
    required this.courseName,
    required this.classroomName,
    this.teacherName,
    this.teacherAvatar,
  });

  final String courseId;
  final String classroomId;
  final String courseName;
  final String classroomName;
  final String? teacherName;
  final String? teacherAvatar;

  String get displayName => classroomName.isEmpty ? courseName : '$courseName · $classroomName';

  static CourseResource? fromJson(Map<String, dynamic> json) {
    final courseId = (json['course_id'] ?? json['courseId'] ?? '').toString();
    final classroomId = (json['classroom_id'] ?? json['classroomId'] ?? '').toString();
    if (courseId.isEmpty && classroomId.isEmpty) return null;
    final teacher = json['teacher'];
    return CourseResource(
      courseId: courseId,
      classroomId: classroomId,
      courseName: (json['course_name'] ?? json['courseName'] ?? '未命名课程').toString(),
      classroomName: (json['classroom_name'] ?? json['classroomName'] ?? '').toString(),
      teacherName: teacher is Map ? teacher['name']?.toString() : null,
      teacherAvatar: teacher is Map ? teacher['avatar']?.toString() : null,
    );
  }
}

/// A12 返回的正在上课条目。
class OnLesson {
  OnLesson({required this.courseId, required this.lessonId});

  final String courseId;
  final String lessonId;

  static OnLesson? fromJson(Map<String, dynamic> json) {
    final lessonId = (json['lessonId'] ?? json['lessonid'] ?? '').toString();
    if (lessonId.isEmpty) return null;
    return OnLesson(
      courseId: (json['courseId'] ?? json['course_id'] ?? '').toString(),
      lessonId: lessonId,
    );
  }
}

/// 首页的一条课堂卡片：课程信息 + 当前课堂。
class ActiveClassroom {
  ActiveClassroom({required this.onLesson, this.course});

  final OnLesson onLesson;
  final CourseResource? course;

  String get lessonId => onLesson.lessonId;

  String get title => course?.courseName ?? '课堂 ${onLesson.lessonId}';

  String get subtitle => course?.classroomName ?? '';
}
