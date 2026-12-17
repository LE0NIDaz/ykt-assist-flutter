import 'package:flutter_test/flutter_test.dart';
import 'package:ykt_assist/ws/classroom_socket.dart';

ClassroomEvent event(Map<String, dynamic> raw) =>
    ClassroomEvent((raw['op'] ?? 'slide').toString(), raw);

void main() {
  group('翻页事件页码解析', () {
    test('顶层 si（雨课堂实际推送的形态）', () {
      expect(event({'op': 'slide', 'si': 3}).slideNumber, 3);
    });

    test('顶层 slideindex', () {
      expect(event({'op': 'slide', 'slideindex': 5}).slideNumber, 5);
    });

    test('嵌套 slide.si', () {
      expect(
        event({
          'op': 'slide',
          'slide': {'si': 7, 'pres': 'p1'},
        }).slideNumber,
        7,
      );
    });

    test('数字字符串也能解析', () {
      expect(event({'op': 'slide', 'si': '9'}).slideNumber, 9);
    });

    test('没有页码时返回 null，不能默认成 1', () {
      expect(event({'op': 'slide'}).slideNumber, isNull);
      expect(event({'op': 'slide', 'si': 0}).slideNumber, isNull);
    });
  });

  group('课件 ID 解析', () {
    test('顶层 presentation', () {
      expect(event({'op': 'hello', 'presentation': '123'}).presentationId, '123');
    });

    test('顶层 pres', () {
      expect(event({'op': 'slide', 'pres': '456'}).presentationId, '456');
    });

    test('嵌套 slide.pres', () {
      expect(
        event({
          'op': 'slide',
          'slide': {'pres': '789'},
        }).presentationId,
        '789',
      );
    });

    test('空字符串视为没有', () {
      expect(event({'op': 'hello', 'presentation': ''}).presentationId, isNull);
    });
  });
}
