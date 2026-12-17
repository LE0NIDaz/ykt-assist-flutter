import 'package:flutter/foundation.dart';

/// 会话状态广播：任何请求收到 401/403 时通知界面"登录失效了"。
///
/// 雨课堂同一账号在别处登录会让当前 Cookie 失效，表现为 403；
/// 这里只负责广播，具体怎么提示由界面决定。
class SessionBus {
  SessionBus._();

  static final ValueNotifier<int> expiredTick = ValueNotifier<int>(0);

  static void markExpired() {
    expiredTick.value++;
  }

  static void reset() {
    expiredTick.value = 0;
  }
}
