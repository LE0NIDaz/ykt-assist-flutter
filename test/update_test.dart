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
}
