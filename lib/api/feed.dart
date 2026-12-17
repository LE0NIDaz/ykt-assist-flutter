import '../core/http.dart';
import '../models/feed.dart';

class FeedPageResult {
  FeedPageResult({required this.items, required this.nextCursor});

  final List<FeedItem> items;

  /// 下一页游标（末条原始 sort）；为 null 表示没有更多。
  final String? nextCursor;

  bool get hasMore => nextCursor != null && nextCursor!.isNotEmpty;
}

/// 最近动态。第一页不带 searchAfter，后续页使用上一页末条的原始 sort 字符串。
Future<FeedPageResult> fetchFeed(
  RainHttp http, {
  required String uid,
  int size = 10,
  String? searchAfter,
  List<int> types = const [],
}) async {
  final body = <String, dynamic>{
    'size': size,
    'type': types,
    'beginTime': null,
    'endTime': null,
  };
  if (searchAfter != null && searchAfter.isNotEmpty) {
    body['searchAfter'] = searchAfter;
  }
  final result = await http.json('/api/v3/activities/received/', method: 'POST', uid: uid, body: body);
  if (!result.ok) {
    throw Exception(result.message ?? '动态加载失败（code ${result.code}）');
  }
  final items = <FeedItem>[];
  for (final item in result.dataList) {
    if (item is Map) {
      final parsed = FeedItem.fromJson(Map<String, dynamic>.from(item));
      if (parsed != null) items.add(parsed);
    }
  }
  String? cursor;
  if (items.length >= size) {
    final last = items.last.sort;
    if (last.isNotEmpty) cursor = last;
  }
  return FeedPageResult(items: items, nextCursor: cursor);
}
