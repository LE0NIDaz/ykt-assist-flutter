import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/prefs.dart';
import '../core/servers.dart';
import '../models/user.dart';

/// 多账号存储。当前账号与默认服务都持久化。
class AccountStore {
  AccountStore._();

  static final AccountStore instance = AccountStore._();

  static const _accountsKey = 'accounts';
  static const _currentKey = 'current_account';
  static const _defaultServerKey = 'default_server';

  final List<RainUser> _users = [];
  String? _currentId;
  RainServer _server = RainServer.yuketang;

  /// 账号列表或当前账号变化时递增，界面用它刷新。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  List<RainUser> get users => List.unmodifiable(_users);

  RainServer get server => current?.server ?? _server;

  RainUser? get current {
    final id = _currentId;
    if (id == null) return null;
    for (final user in _users) {
      if (user.storageId == id) return user;
    }
    return null;
  }

  bool get hasSession => current != null;

  Future<void> load() async {
    final raw = Prefs.getString(_accountsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              final user = RainUser.fromJson(Map<String, dynamic>.from(item));
              if (user.uid.isNotEmpty) _users.add(user);
            }
          }
        }
      } catch (_) {
        // 忽略损坏的账号列表，用户重新登录即可。
      }
    }
    _currentId = Prefs.getString(_currentKey);
    if (_currentId != null && current == null) {
      _currentId = null;
    }
    _server = RainServer.fromStorageKey(Prefs.getString(_defaultServerKey) ?? RainServer.yuketang.storageKey);
    revision.value++;
  }

  Future<void> _save() async {
    final payload = jsonEncode(_users.map((e) => e.toJson()).toList());
    await Prefs.setString(_accountsKey, payload);
    if (_currentId == null) {
      await Prefs.remove(_currentKey);
    } else {
      await Prefs.setString(_currentKey, _currentId!);
    }
    revision.value++;
  }

  Future<void> setDefaultServer(RainServer server) async {
    _server = server;
    await Prefs.setString(_defaultServerKey, server.storageKey);
    revision.value++;
  }

  /// 登录成功后加入列表；同服务器同 user_id 视为更新，不重复。
  Future<void> add(RainUser user, {bool makeCurrent = true}) async {
    final index = _users.indexWhere((e) => e.storageId == user.storageId);
    if (index >= 0) {
      _users[index] = user;
    } else {
      _users.add(user);
    }
    if (makeCurrent) _currentId = user.storageId;
    _server = user.server;
    await Prefs.setString(_defaultServerKey, user.server.storageKey);
    await _save();
  }

  Future<void> switchTo(RainUser user) async {
    _currentId = user.storageId;
    _server = user.server;
    await Prefs.setString(_defaultServerKey, user.server.storageKey);
    await _save();
  }

  Future<void> remove(RainUser user) async {
    _users.removeWhere((e) => e.storageId == user.storageId);
    if (_currentId == user.storageId) {
      _currentId = _users.isEmpty ? null : _users.first.storageId;
    }
    await _save();
  }

  Future<void> clearCurrent() async {
    _currentId = null;
    await _save();
  }

  /// 同一服务器的其它账号（多账号同步用）。
  List<RainUser> othersOn(RainServer server) {
    final id = _currentId;
    return _users
        .where((e) => e.server == server && e.storageId != id)
        .toList(growable: false);
  }

  List<RainUser> onServer(RainServer server) =>
      _users.where((e) => e.server == server).toList(growable: false);
}
