import '../core/servers.dart';

/// 一堂课的本地凭证：HTTP Bearer + WebSocket lessonToken。
class ClassroomCredential {
  ClassroomCredential({
    required this.server,
    required this.uid,
    required this.lessonId,
    required this.bearer,
    required this.lessonToken,
    this.lessonName,
    this.courseName,
    this.savedAt,
  });

  final RainServer server;
  final String uid;
  final String lessonId;
  final String bearer;
  final String lessonToken;
  final String? lessonName;
  final String? courseName;
  final int? savedAt;

  String get key => '${server.storageKey}/$uid/$lessonId';

  String get displayName {
    final name = courseName ?? lessonName;
    if (name != null && name.isNotEmpty) return name;
    return '课堂 $lessonId';
  }

  ClassroomCredential copyWith({String? lessonName, String? courseName}) => ClassroomCredential(
        server: server,
        uid: uid,
        lessonId: lessonId,
        bearer: bearer,
        lessonToken: lessonToken,
        lessonName: lessonName ?? this.lessonName,
        courseName: courseName ?? this.courseName,
        savedAt: savedAt,
      );

  Map<String, dynamic> toJson() => {
        'lessonId': lessonId,
        'bearer': bearer,
        'lessonToken': lessonToken,
        'lessonName': lessonName,
        'courseName': courseName,
        'savedAt': savedAt,
      };

  static ClassroomCredential? fromJson(
    Map<String, dynamic> json, {
    required RainServer server,
    required String uid,
  }) {
    final lessonId = (json['lessonId'] ?? '').toString();
    final bearer = (json['bearer'] ?? '').toString();
    final lessonToken = (json['lessonToken'] ?? '').toString();
    if (lessonId.isEmpty || bearer.isEmpty || lessonToken.isEmpty) return null;
    return ClassroomCredential(
      server: server,
      uid: uid,
      lessonId: lessonId,
      bearer: bearer,
      lessonToken: lessonToken,
      lessonName: json['lessonName']?.toString(),
      courseName: json['courseName']?.toString(),
      savedAt: json['savedAt'] is num ? (json['savedAt'] as num).toInt() : null,
    );
  }
}
