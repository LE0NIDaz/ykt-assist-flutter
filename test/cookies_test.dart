import 'package:flutter_test/flutter_test.dart';
import 'package:ykt_assist/core/cookies.dart';
import 'package:ykt_assist/core/errors.dart';

void main() {
  group('粘贴 Cookie 解析', () {
    test('普通 Cookie 字符串', () {
      final values = CookieStore.parsePasted(
        'sessionid=abc123; csrftoken=xyz; sid=1',
        host: 'www.yuketang.cn',
      );
      expect(values['sessionid'], 'abc123');
      expect(values['csrftoken'], 'xyz');
      expect(values['sid'], '1');
    });

    test('支持 Cookie: 前缀与多余空格', () {
      final values = CookieStore.parsePasted('Cookie:  sessionid=abc ;  csrftoken=xyz ', host: 'x');
      expect(values, {'sessionid': 'abc', 'csrftoken': 'xyz'});
    });

    test('拒绝带换行的整段请求头', () {
      expect(
        () => CookieStore.parsePasted('Cookie: sessionid=abc\r\nUser-Agent: x', host: 'x'),
        throwsA(isA<RainException>()),
      );
    });

    test('没有有效字段时报错', () {
      expect(() => CookieStore.parsePasted(';;;', host: 'x'), throwsA(isA<RainException>()));
      expect(() => CookieStore.parsePasted('', host: 'x'), throwsA(isA<RainException>()));
    });

    test('忽略非法 Cookie 名', () {
      final values = CookieStore.parsePasted('bad name=1; ok=2', host: 'x');
      expect(values.containsKey('bad name'), isFalse);
      expect(values['ok'], '2');
    });

    test('等号出现在值里时保留', () {
      final values = CookieStore.parsePasted('token=a=b=c', host: 'x');
      expect(values['token'], 'a=b=c');
    });
  });
}
