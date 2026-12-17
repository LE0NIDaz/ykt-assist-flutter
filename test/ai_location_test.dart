import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ykt_assist/models/location.dart';
import 'package:ykt_assist/models/presentation.dart';
import 'package:ykt_assist/state/ai.dart';

Problem _single() => Problem(
      problemId: 'p1',
      problemType: ProblemType.single,
      body: '<p>下面哪个是 1+1？</p>',
      options: [
        ProblemOption(key: 'A', value: '1'),
        ProblemOption(key: 'B', value: '2'),
      ],
    );

String _payload({
  String token = 't',
  int type = 1,
  String status = 'answered',
  List<String> keys = const ['B'],
  List<String> blanks = const [],
  String text = '',
  double confidence = 0.9,
}) {
  return jsonEncode({
    'schema_version': 1,
    'question_token': token,
    'problem_type': type,
    'status': status,
    'answer': {'option_keys': keys, 'blank_values': blanks, 'text': text},
    'explanation': '因为 1+1=2',
    'confidence': confidence,
  });
}

void main() {
  group('AI 结果校验', () {
    test('合法单选结果可以填入草稿', () {
      final suggestion = AiClient.parseResponse(_payload(), token: 't', problem: _single());
      expect(suggestion.usable, isTrue);
      expect(suggestion.optionKeys, ['B']);
      final draft = suggestion.toDraft();
      expect(draft.optionKeys, {'B'});
      expect(draft.validate(_single()), isNull);
    });

    test('允许完整的 Markdown JSON 围栏', () {
      final fenced = '```json\n${_payload()}\n```';
      final suggestion = AiClient.parseResponse(fenced, token: 't', problem: _single());
      expect(suggestion.usable, isTrue);
    });

    test('token 不一致时拒绝', () {
      expect(
        () => AiClient.parseResponse(_payload(token: 'other'), token: 't', problem: _single()),
        throwsA(isA<Exception>()),
      );
    });

    test('题型不一致时拒绝', () {
      expect(
        () => AiClient.parseResponse(_payload(type: 2), token: 't', problem: _single()),
        throwsA(isA<Exception>()),
      );
    });

    test('使用不存在的选项时拒绝', () {
      expect(
        () => AiClient.parseResponse(_payload(keys: ['Z']), token: 't', problem: _single()),
        throwsA(isA<Exception>()),
      );
    });

    test('单选给多个选项时拒绝', () {
      expect(
        () => AiClient.parseResponse(_payload(keys: ['A', 'B']), token: 't', problem: _single()),
        throwsA(isA<Exception>()),
      );
    });

    test('uncertain 必须清空答案', () {
      final suggestion = AiClient.parseResponse(
        _payload(status: 'uncertain', keys: ['B']),
        token: 't',
        problem: _single(),
      );
      expect(suggestion.usable, isFalse);
      expect(suggestion.optionKeys, isEmpty);
    });

    test('置信度越界时拒绝', () {
      expect(
        () => AiClient.parseResponse(_payload(confidence: 1.5), token: 't', problem: _single()),
        throwsA(isA<Exception>()),
      );
    });

    test('不是单个 JSON 对象时拒绝', () {
      expect(
        () => AiClient.parseResponse('答案应该是 B', token: 't', problem: _single()),
        throwsA(isA<Exception>()),
      );
      expect(
        () => AiClient.parseResponse('{}{}', token: 't', problem: _single()),
        throwsA(isA<Exception>()),
      );
    });

    test('填空数量必须与题目一致', () {
      final problem = Problem(
        problemId: 'b1',
        problemType: ProblemType.blank,
        body: '填空',
        blanks: [ProblemBlank(number: 1), ProblemBlank(number: 2)],
      );
      expect(
        () => AiClient.parseResponse(
          _payload(type: 4, keys: const [], blanks: ['只有一个']),
          token: 't',
          problem: problem,
        ),
        throwsA(isA<Exception>()),
      );
      final ok = AiClient.parseResponse(
        _payload(type: 4, keys: const [], blanks: ['甲', '乙']),
        token: 't',
        problem: problem,
      );
      expect(ok.usable, isTrue);
      expect(ok.blankValues, ['甲', '乙']);
    });
  });

  group('位置签到状态解析', () {
    test('data 包装并带 session 坐标', () {
      final state = LocationState.fromJson({
        'code': 0,
        'data': {
          'signed': false,
          'needLocationSignIn': true,
          'session': {'centerLat': 31.2, 'centerLng': 121.4},
          'address': '某教室',
        },
      });
      expect(state, isNotNull);
      expect(state!.signed, isFalse);
      expect(state.centerLat, 31.2);
      expect(state.canSubmit, isTrue);
      expect(state.address, '某教室');
    });

    test('已签到时不可再提交', () {
      final state = LocationState.fromJson({
        'signed': true,
        'lat': 31.2,
        'lng': 121.4,
      });
      expect(state!.signed, isTrue);
      expect(state.canSubmit, isFalse);
    });

    test('只有一半坐标时不给提交', () {
      final state = LocationState.fromJson({
        'signed': false,
        'data': {
          'session': {'centerLat': 31.2},
        },
      });
      expect(state!.hasVerifiableTarget, isFalse);
      expect(state.canSubmit, isFalse);
    });

    test('越界坐标被丢弃', () {
      final state = LocationState.fromJson({
        'signed': false,
        'lat': 200,
        'lng': 121,
      });
      expect(state!.hasVerifiableTarget, isFalse);
    });

    test('字符串布尔与秒级时间戳兼容', () {
      final state = LocationState.fromJson({
        'signed': 'true',
        'checkInTime': 1700000000,
        'lat': '31.2',
        'lng': '121.4',
      });
      expect(state!.signed, isTrue);
      expect(state.checkInTimeMs, 1700000000000);
    });
  });
}
