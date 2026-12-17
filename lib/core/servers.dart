/// 四个雨课堂服务。标准 / 荷塘 / 长江 / 黄河。
enum RainServer {
  yuketang('标准雨课堂', 'www.yuketang.cn'),
  pro('荷塘雨课堂', 'pro.yuketang.cn'),
  changjiang('长江雨课堂', 'changjiang.yuketang.cn'),
  huanghe('黄河雨课堂', 'huanghe.yuketang.cn');

  const RainServer(this.label, this.host);

  final String label;
  final String host;

  String get baseUrl => 'https://$host';

  String get wsUrl => 'wss://$host/wsapp/';

  /// 用于本地存储隔离，避免不同服务的同名 ID 互相覆盖。
  String get storageKey => host;

  static RainServer? fromHost(String host) {
    for (final s in RainServer.values) {
      if (s.host == host) return s;
    }
    return null;
  }

  static RainServer fromStorageKey(String key) {
    for (final s in RainServer.values) {
      if (s.storageKey == key) return s;
    }
    return RainServer.yuketang;
  }
}
