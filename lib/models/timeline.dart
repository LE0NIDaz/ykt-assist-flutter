/// 课堂 timeline 的纯解析逻辑。
///
/// 老师没在放映（或刚结束放映）时，WebSocket 的 hello 不带 presentation，
/// 但 timeline 里仍有历史 slide 事件。原版 Android 客户端就是从这里兜底，
/// 抽成纯函数便于单测。
library;

/// timeline 里的一条题目事件。
class TimelineProblem {
  TimelineProblem({required this.problemId, this.dtMs, this.limitSeconds});

  final String problemId;
  final int? dtMs;
  final int? limitSeconds;
}

int? _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

String? _asText(dynamic value) {
  if (value == null) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}

/// 反向找最后一个 slide 事件的课件 ID。
String? presFromTimeline(List<Map<String, dynamic>> timeline) {
  for (final entry in timeline.reversed) {
    if (entry['type']?.toString() != 'slide') continue;
    final pres = _asText(entry['pres']);
    if (pres != null) return pres;
  }
  return null;
}

/// timeline 里最后一个 slide 的页码（老师停在哪一页）。
int? lastSlideNumber(List<Map<String, dynamic>> timeline) {
  for (final entry in timeline.reversed) {
    if (entry['type']?.toString() != 'slide') continue;
    final si = _asInt(entry['si']);
    if (si != null) return si;
  }
  return null;
}

/// timeline 里所有开放过的题目，按出现顺序。
List<TimelineProblem> problemsFromTimeline(List<Map<String, dynamic>> timeline) {
  final result = <TimelineProblem>[];
  for (final entry in timeline) {
    if (entry['type']?.toString() != 'problem') continue;
    final id = _asText(entry['prob']);
    if (id == null) continue;
    result.add(TimelineProblem(
      problemId: id,
      dtMs: _asInt(entry['dt']),
      limitSeconds: _asInt(entry['limit']),
    ));
  }
  return result;
}
