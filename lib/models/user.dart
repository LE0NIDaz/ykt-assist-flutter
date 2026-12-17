import '../core/servers.dart';

class RainUser {
  RainUser({
    required this.uid,
    required this.server,
    required this.name,
    this.avatar,
    this.school,
    this.phone,
    this.addedAt,
  });

  final String uid;
  final RainServer server;
  final String name;
  final String? avatar;
  final String? school;
  final String? phone;
  final int? addedAt;

  String get storageId => '${server.storageKey}/$uid';

  RainUser copyWith({String? name, String? avatar, String? school, String? phone}) {
    return RainUser(
      uid: uid,
      server: server,
      name: name ?? this.name,
      avatar: avatar ?? this.avatar,
      school: school ?? this.school,
      phone: phone ?? this.phone,
      addedAt: addedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'uid': uid,
        'server': server.storageKey,
        'name': name,
        'avatar': avatar,
        'school': school,
        'phone': phone,
        'addedAt': addedAt,
      };

  static RainUser fromJson(Map<String, dynamic> json) {
    return RainUser(
      uid: (json['uid'] ?? '').toString(),
      server: RainServer.fromStorageKey((json['server'] ?? '').toString()),
      name: (json['name'] ?? '未命名').toString(),
      avatar: json['avatar']?.toString(),
      school: json['school']?.toString(),
      phone: json['phone']?.toString(),
      addedAt: json['addedAt'] is num ? (json['addedAt'] as num).toInt() : null,
    );
  }

  /// 用 A04 的 user_profile 构造。
  static RainUser? fromProfile(Map<String, dynamic> profile, RainServer server) {
    final uid = profile['user_id']?.toString();
    if (uid == null || uid.trim().isEmpty) return null;
    return RainUser(
      uid: uid.trim(),
      server: server,
      name: (profile['name'] ?? '未命名').toString(),
      avatar: profile['avatar']?.toString() ?? profile['avatar_96']?.toString(),
      school: profile['school']?.toString(),
      phone: profile['phone_number']?.toString(),
      addedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }
}
