import 'package:flutter_test/flutter_test.dart';

import 'package:ykt_assist/state/update_service.dart';

void main() {
  group('版本比较', () {
    test('按数字逐段比较', () {
      expect(UpdateService.compareVersions('1.0.67', '1.0.66'), greaterThan(0));
      expect(UpdateService.compareVersions('v1.0.67', '1.0.66'), greaterThan(0));
      expect(UpdateService.compareVersions('1.0.66', '1.0.66'), 0);
      expect(UpdateService.compareVersions('1.0.66', '1.0.67'), lessThan(0));
      expect(UpdateService.compareVersions('1.10.0', '1.9.9'), greaterThan(0));
      expect(UpdateService.compareVersions('2', '1.9.9'), greaterThan(0));
      expect(UpdateService.compareVersions('1.0.66+67', '1.0.66'), 0);
    });
  });

  group('更新必要性解析', () {
    test('识别“必要性：必须更新 / 可选更新”', () {
      expect(necessityFromNotes('必要性：必须更新\n修复签到'), UpdateNecessity.required);
      expect(necessityFromNotes('更新必要性: 可选更新\n优化体验'), UpdateNecessity.optional);
      expect(necessityFromNotes('必要性：推荐\n变化'), UpdateNecessity.optional);
    });

    test('识别方括号标记，缺省为可选', () {
      expect(necessityFromNotes('【必须更新】接口有变化'), UpdateNecessity.required);
      expect(necessityFromNotes('[必须更新]'), UpdateNecessity.required);
      expect(necessityFromNotes('只是普通更新说明'), UpdateNecessity.optional);
    });
  });
}
