import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ykt_assist/core/prefs.dart';
import 'package:ykt_assist/state/ai.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.init();
  });

  test('默认不自动提交，延时为 0', () {
    final config = AiConfig.load();
    expect(config.autoSubmit, isFalse);
    expect(config.autoSubmitEnabled, isFalse);
    expect(config.effectiveDelaySeconds, 0);
  });

  test('开关与延时可以持久化', () async {
    final config = AiConfig(
      endpoint: 'https://example.com/v1',
      model: 'gpt-test',
      autoSubmit: true,
      submitDelaySeconds: 10,
    );
    await config.save();

    final loaded = AiConfig.load();
    expect(loaded.autoSubmit, isTrue);
    expect(loaded.autoSubmitEnabled, isTrue);
    expect(loaded.effectiveDelaySeconds, 10);
    expect(loaded.model, 'gpt-test');
  });

  test('关掉开关后不再自动提交，但延时不丢', () async {
    await AiConfig(endpoint: 'https://example.com/v1', model: 'm', autoSubmit: true, submitDelaySeconds: 20).save();
    final reopened = AiConfig.load();
    reopened.autoSubmit = false;
    await reopened.save();

    final loaded = AiConfig.load();
    expect(loaded.autoSubmitEnabled, isFalse);
    expect(loaded.effectiveDelaySeconds, 20);
  });

  test('越界延时读回来会被夹到上限', () async {
    await Prefs.setString(
      'ai_config',
      jsonEncode({'endpoint': 'https://e/v1', 'model': 'm', 'autoSubmit': true, 'submitDelaySeconds': 9999}),
    );
    expect(AiConfig.load().effectiveDelaySeconds, AiConfig.maxDelaySeconds);
  });

  test('脏数据不会让配置读取崩掉', () async {
    await Prefs.setString('ai_config', 'not json');
    final config = AiConfig.load();
    expect(config.endpoint, isEmpty);
    expect(config.autoSubmit, isFalse);
  });

  test('清除配置后回到默认', () async {
    await AiConfig(endpoint: 'https://e/v1', model: 'm', autoSubmit: true, submitDelaySeconds: 5).save();
    await AiConfig.clear();
    expect(AiConfig.load().autoSubmit, isFalse);
  });

  group('接口地址归一', () {
    test('Base URL 自动补 /chat/completions', () {
      expect(
        AiConfig(endpoint: 'https://api.example.com/v1', model: 'm').chatCompletionsUrl,
        'https://api.example.com/v1/chat/completions',
      );
    });

    test('末尾多余斜杠会被去掉', () {
      expect(
        AiConfig(endpoint: 'https://api.example.com/v1/', model: 'm').chatCompletionsUrl,
        'https://api.example.com/v1/chat/completions',
      );
    });

    test('已经写全的地址不会重复拼接', () {
      expect(
        AiConfig(endpoint: 'https://api.example.com/v1/chat/completions', model: 'm')
            .chatCompletionsUrl,
        'https://api.example.com/v1/chat/completions',
      );
    });

    test('拒绝 HTTP、账号密码和查询参数', () {
      expect(AiConfig(endpoint: 'http://a.com/v1', model: 'm').validate(), isNotNull);
      expect(AiConfig(endpoint: 'https://u:p@a.com/v1', model: 'm').validate(), isNotNull);
      expect(AiConfig(endpoint: 'https://a.com/v1?x=1', model: 'm').validate(), isNotNull);
      expect(AiConfig(endpoint: 'https://a.com/v1', model: '').validate(), isNotNull);
      expect(AiConfig(endpoint: 'https://a.com/v1', model: 'm').validate(), isNull);
    });
  });
}
