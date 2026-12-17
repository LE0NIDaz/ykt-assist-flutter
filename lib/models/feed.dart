import '../core/errors.dart';

/// 动态（最近动态）里的一条记录。
class FeedItem {
  FeedItem({
    required this.id,
    required this.coursewareType,
    required this.coursewareId,
    required this.title,
    required this.sort,
    this.createTimeMs,
    this.courseId,
    this.courseName,
    this.classroomId,
    this.classroomName,
    this.teacher,
    this.content,
  });

  final String id;

  /// 14 课堂记录，5 作业，其他值原样展示。
  final int coursewareType;
  final String coursewareId;
  final String title;

  /// 服务端原始游标字符串，必须原样回传。
  final String sort;
  final int? createTimeMs;
  final String? courseId;
  final String? courseName;
  final String? classroomId;
  final String? classroomName;
  final String? teacher;
  final String? content;

  bool get isLesson => coursewareType == 14;

  bool get isHomework => coursewareType == 5;

  String get typeLabel {
    if (isLesson) return '课堂';
    if (isHomework) return '作业';
    return '动态';
  }

  String get courseLabel {
    final name = courseName;
    if (name != null && name.isNotEmpty) return name;
    return '未知课程';
  }

  DateTime? get createTime => createTimeMs == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(createTimeMs!);

  static FeedItem? fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString();
    if (id.isEmpty) return null;
    final typeRaw = json['coursewareType'];
    final sort = (json['sort'] ?? '').toString();
    return FeedItem(
      id: id,
      coursewareType: typeRaw is num ? typeRaw.toInt() : int.tryParse('${typeRaw ?? ''}') ?? 0,
      coursewareId: (json['coursewareId'] ?? '').toString(),
      title: (json['coursewareTitle'] ?? '未命名').toString(),
      sort: sort,
      createTimeMs: normalizeEpochMs(json['createTime']),
      courseId: json['courseId']?.toString(),
      courseName: json['courseName']?.toString(),
      classroomId: json['classroomId']?.toString(),
      classroomName: json['classroomName']?.toString(),
      teacher: json['teacher']?.toString(),
      content: json['content']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'coursewareType': coursewareType,
        'coursewareId': coursewareId,
        'title': title,
        'sort': sort,
        'createTime': createTimeMs,
        'courseId': courseId,
        'courseName': courseName,
        'classroomId': classroomId,
        'classroomName': classroomName,
        'teacher': teacher,
        'content': content,
      };
}

/// 历史课堂详情（课堂信息 + 签到状态 + 课件摘要）。
class LessonReport {
  LessonReport({
    required this.lessonId,
    this.lessonName,
    this.teacherName,
    this.courseName,
    this.classroomName,
    this.startMs,
    this.endMs,
    this.signed,
    this.checkInTimeMs,
    this.checkInName,
    this.checkInChannel,
    this.presentations = const [],
  });

  final String lessonId;
  final String? lessonName;
  final String? teacherName;
  final String? courseName;
  final String? classroomName;
  final int? startMs;
  final int? endMs;
  final bool? signed;
  final int? checkInTimeMs;
  final String? checkInName;
  final String? checkInChannel;
  final List<LessonPresentationSummary> presentations;

  bool get finished => endMs != null && DateTime.now().millisecondsSinceEpoch > endMs!;

  static LessonReport fromJson(Map<String, dynamic> data, String requestedLessonId) {
    final lessonId = (data['lessonId'] ?? requestedLessonId).toString();
    final detail = data['detail'];
    final detailMap = detail is Map ? Map<String, dynamic>.from(detail) : <String, dynamic>{};
    final valid = detailMap['valid'];
    bool? signed;
    if (valid is num) {
      signed = valid.toInt() == 1;
    } else if (valid is String) {
      signed = valid == '1';
    }
    final presentations = <LessonPresentationSummary>[];
    final rawPresentations = data['presentation'];
    if (rawPresentations is List) {
      for (final item in rawPresentations) {
        if (item is Map) {
          final parsed = LessonPresentationSummary.fromJson(Map<String, dynamic>.from(item));
          if (parsed != null) presentations.add(parsed);
        }
      }
    }
    return LessonReport(
      lessonId: lessonId,
      lessonName: data['lessonName']?.toString(),
      teacherName: data['teacherName']?.toString(),
      courseName: data['courseName']?.toString(),
      classroomName: data['classroomName']?.toString(),
      startMs: normalizeEpochMs(data['start']),
      endMs: normalizeEpochMs(data['end']),
      signed: signed,
      checkInTimeMs: normalizeEpochMs(detailMap['checkInTime']),
      checkInName: detailMap['checkInName']?.toString(),
      checkInChannel: detailMap['checkInChannel']?.toString(),
      presentations: presentations,
    );
  }
}

class LessonPresentationSummary {
  LessonPresentationSummary({
    required this.presentationId,
    required this.title,
    this.cover,
    this.totalCount,
    this.problemCount,
    this.showPresentation = false,
  });

  final String presentationId;
  final String title;
  final String? cover;
  final int? totalCount;
  final int? problemCount;
  final bool showPresentation;

  static LessonPresentationSummary? fromJson(Map<String, dynamic> json) {
    final id = (json['presentationId'] ?? json['presentation_id'] ?? '').toString();
    if (id.isEmpty) return null;
    return LessonPresentationSummary(
      presentationId: id,
      title: (json['title'] ?? '课件').toString(),
      cover: json['cover']?.toString(),
      totalCount: json['totalCount'] is num ? (json['totalCount'] as num).toInt() : null,
      problemCount: json['problemCount'] is num ? (json['problemCount'] as num).toInt() : null,
      showPresentation: json['showPresentation'] == true,
    );
  }
}
