/// 题型编号，与雨课堂原始 problemType 对应。
class ProblemType {
  static const single = 1;
  static const multiple = 2;
  static const vote = 3;
  static const blank = 4;
  static const subjective = 5;
  static const judge = 6;

  static String label(int type) {
    switch (type) {
      case single:
        return '单选';
      case multiple:
        return '多选';
      case vote:
        return '投票';
      case blank:
        return '填空';
      case subjective:
        return '主观题';
      case judge:
        return '判断';
      default:
        return '题型 $type';
    }
  }

  static bool isChoice(int type) => type == single || type == multiple || type == vote || type == judge;
}

class ProblemOption {
  ProblemOption({required this.key, required this.value});

  final String key;
  final String value;

  static ProblemOption? fromJson(Map<String, dynamic> json) {
    final key = json['key']?.toString();
    if (key == null || key.isEmpty) return null;
    return ProblemOption(key: key, value: (json['value'] ?? '').toString());
  }
}

class ProblemBlank {
  ProblemBlank({
    required this.number,
    this.score,
    this.caseSensitive = false,
    this.fuzzyMatch = false,
  });

  final int number;
  final double? score;
  final bool caseSensitive;
  final bool fuzzyMatch;

  static ProblemBlank fromJson(Map<String, dynamic> json, int fallbackIndex) {
    return ProblemBlank(
      number: json['num'] is num ? (json['num'] as num).toInt() : fallbackIndex,
      score: json['score'] is num ? (json['score'] as num).toDouble() : null,
      caseSensitive: json['caseSensitive'] == true,
      fuzzyMatch: json['fuzzyMatch'] == true,
    );
  }
}

class Problem {
  Problem({
    required this.problemId,
    required this.problemType,
    required this.body,
    this.score,
    this.remark,
    this.hasRemark = false,
    this.options = const [],
    this.blanks = const [],
    this.pollingCount,
    this.dt,
    this.cover,
    this.hasResult = false,
  });

  final String problemId;
  final int problemType;

  /// 题干，可能含 HTML。
  final String body;

  /// 图片题干（历史课件接口里主观题等只给 cover 图，没有 body）。
  final String? cover;
  final double? score;
  final String? remark;
  final bool hasRemark;
  final List<ProblemOption> options;
  final List<ProblemBlank> blanks;
  final int? pollingCount;
  final int? dt;

  /// 课件接口返回的 result 非空，说明这个账号已经作答过（服务端记录）。
  final bool hasResult;

  bool get isChoice => ProblemType.isChoice(problemType);

  /// 选择题最多可选数量；投票题受 pollingCount 限制。
  int? get maxSelectable {
    if (problemType == ProblemType.multiple) return options.length;
    if (problemType == ProblemType.vote) {
      final count = pollingCount;
      if (count != null && count > 0 && count < options.length) return count;
      return 1;
    }
    return 1;
  }

  static Problem? fromJson(Map<String, dynamic> json) {
    final id = (json['problemId'] ?? json['problem_id'] ?? json['prob'] ?? '').toString();
    if (id.isEmpty) return null;
    final typeRaw = json['problemType'] ?? json['problem_type'];
    final type = typeRaw is num ? typeRaw.toInt() : int.tryParse('${typeRaw ?? ''}') ?? 0;
    final options = <ProblemOption>[];
    final rawOptions = json['options'];
    if (rawOptions is List) {
      for (final item in rawOptions) {
        if (item is Map) {
          final parsed = ProblemOption.fromJson(Map<String, dynamic>.from(item));
          if (parsed != null) options.add(parsed);
        }
      }
    }
    final blanks = <ProblemBlank>[];
    final rawBlanks = json['blanks'];
    if (rawBlanks is List) {
      for (var i = 0; i < rawBlanks.length; i++) {
        final item = rawBlanks[i];
        if (item is Map) {
          blanks.add(ProblemBlank.fromJson(Map<String, dynamic>.from(item), i));
        }
      }
    }
    return Problem(
      problemId: id,
      problemType: type,
      body: (json['body'] ?? '').toString(),
      score: json['score'] is num ? (json['score'] as num).toDouble() : null,
      remark: json['remark']?.toString(),
      hasRemark: json['hasRemark'] == true,
      options: options,
      blanks: blanks,
      pollingCount: json['pollingCount'] is num ? (json['pollingCount'] as num).toInt() : null,
      dt: json['dt'] is num ? (json['dt'] as num).toInt() : null,
      cover: json['cover']?.toString(),
      hasResult: json['result'] != null,
    );
  }
}

class Slide {
  Slide({
    required this.id,
    required this.index,
    this.cover,
    this.coverAlt,
    this.thumbnail,
    this.note,
    this.problem,
  });

  final String id;

  /// 服务端原始 index，可能为 0 起点。
  final int index;
  final String? cover;
  final String? coverAlt;
  final String? thumbnail;
  final String? note;
  final Problem? problem;

  String? get bestImage => coverAlt ?? cover ?? thumbnail;

  static Slide fromJson(Map<String, dynamic> json, int fallbackIndex) {
    final indexRaw = json['index'];
    final index = indexRaw is num ? indexRaw.toInt() : fallbackIndex;
    final problemRaw = json['problem'];
    return Slide(
      id: (json['id'] ?? '$fallbackIndex').toString(),
      index: index,
      cover: json['cover']?.toString(),
      coverAlt: json['coverAlt']?.toString(),
      thumbnail: json['thumbnail']?.toString(),
      note: json['note']?.toString(),
      problem: problemRaw is Map
          ? Problem.fromJson(Map<String, dynamic>.from(problemRaw))
          : null,
    );
  }
}

class Presentation {
  Presentation({
    required this.title,
    required this.width,
    required this.height,
    required this.slides,
    this.presentationId,
  });

  final String title;
  final double width;
  final double height;
  final List<Slide> slides;
  final String? presentationId;

  bool get isEmpty => slides.isEmpty;

  static Presentation fromJson(Map<String, dynamic> json, {String? presentationId}) {
    final rawSlides = json['slides'];
    final slides = <Slide>[];
    if (rawSlides is List) {
      for (var i = 0; i < rawSlides.length; i++) {
        final item = rawSlides[i];
        if (item is Map) {
          slides.add(Slide.fromJson(Map<String, dynamic>.from(item), i));
        }
      }
    }
    return Presentation(
      title: (json['title'] ?? '课件').toString(),
      width: json['width'] is num ? (json['width'] as num).toDouble() : 1280,
      height: json['height'] is num ? (json['height'] as num).toDouble() : 720,
      slides: slides,
      presentationId: presentationId,
    );
  }
}
