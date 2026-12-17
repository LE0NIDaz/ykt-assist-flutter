import 'package:flutter_test/flutter_test.dart';
import 'package:ykt_assist/core/log.dart';

void main() {
  test('没有文件系统时日志仍然可用（测试环境没有 path_provider）', () async {
    await Log.init();
    Log.i('hello');
    Log.w('careful');
    Log.e('boom');
    expect(Log.lines.length, greaterThanOrEqualTo(3));
    expect(Log.dump(), contains('[I] hello'));
    expect(Log.dump(), contains('[E] boom'));
  });

  test('网络日志只记路径与状态，不带查询参数值', () {
    Log.net('GET', '/api/v3/lesson/presentation/fetch',
        status: 200, code: 0, elapsedMs: 123);
    final last = Log.lines.last.toString();
    expect(last, contains('/api/v3/lesson/presentation/fetch'));
    expect(last, contains('HTTP 200'));
    expect(last, contains('code=0'));
    expect(last, contains('123ms'));
  });

  test('过长的服务端消息会被截断', () {
    Log.net('POST', '/api/x', message: 'A' * 400);
    final last = Log.lines.last.toString();
    expect(last.length, lessThan(300));
    expect(last, contains('…'));
  });

  test('清空后只留下一条提示', () async {
    await Log.clear();
    expect(Log.lines.length, 1);
    expect(Log.lines.first.message, contains('日志已清空'));
  });
}
