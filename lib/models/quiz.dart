import 'presentation.dart';

/// 主观题图片答案（已上传到七牛）。
class AnswerImage {
  AnswerImage({required this.picUrl, required this.thumbUrl, this.localPath});

  final String picUrl;
  final String thumbUrl;
  final String? localPath;

  Map<String, dynamic> toJson() => {'pic': picUrl, 'thumb': thumbUrl};
}

/// 单题草稿。切换题目时按 problemId 分别保留。
class AnswerDraft {
  AnswerDraft({
    this.optionKeys = const <String>{},
    this.blanks = const <String>[],
    this.text = '',
    this.images = const <AnswerImage>[],
  });

  final Set<String> optionKeys;
  final List<String> blanks;
  final String text;
  final List<AnswerImage> images;

  bool get isEmpty => optionKeys.isEmpty && blanks.every((e) => e.trim().isEmpty) && text.trim().isEmpty && images.isEmpty;

  AnswerDraft copyWith({
    Set<String>? optionKeys,
    List<String>? blanks,
    String? text,
    List<AnswerImage>? images,
  }) {
    return AnswerDraft(
      optionKeys: optionKeys ?? this.optionKeys,
      blanks: blanks ?? this.blanks,
      text: text ?? this.text,
      images: images ?? this.images,
    );
  }

  /// 构造 A18 / A19 的 result 字段。
  Object? toResult(Problem problem) {
    switch (problem.problemType) {
      case ProblemType.single:
      case ProblemType.multiple:
      case ProblemType.vote:
      case ProblemType.judge:
        final keys = problem.options.map((e) => e.key).where(optionKeys.contains).toList();
        return keys;
      case ProblemType.blank:
        return List<String>.from(blanks).map((e) => e.trim()).toList();
      case ProblemType.subjective:
        return {
          'content': text,
          'pics': images.map((e) => e.toJson()).toList(),
          'videos': <dynamic>[],
        };
      default:
        return null;
    }
  }

  /// 本地校验，返回错误提示；返回 null 表示可以提交。
  String? validate(Problem problem) {
    if (isEmpty) return '请先填写答案';
    if (ProblemType.isChoice(problem.problemType)) {
      if (optionKeys.isEmpty) return '请选择选项';
      if (problem.problemType != ProblemType.multiple) {
        if (optionKeys.length > 1) return '本题只能选择一项';
      }
      final maxSelectable = problem.maxSelectable;
      if (maxSelectable != null && optionKeys.length > maxSelectable) {
        return '本题最多选择 $maxSelectable 项';
      }
      final valid = problem.options.map((e) => e.key).toSet();
      if (!optionKeys.every(valid.contains)) return '答案包含无效选项';
    }
    if (problem.problemType == ProblemType.blank) {
      if (problem.blanks.isNotEmpty && blanks.length != problem.blanks.length) {
        return '填空数量与题目不一致';
      }
      if (blanks.every((e) => e.trim().isEmpty)) return '请至少填写一个空';
    }
    if (problem.problemType == ProblemType.subjective) {
      if (text.trim().isEmpty && images.isEmpty) return '请填写文字或添加图片';
    }
    return null;
  }
}

/// AI 分析结果，严格对应验证过的 JSON 契约。
class AiSuggestion {
  AiSuggestion({
    required this.problemId,
    required this.problemType,
    required this.status,
    required this.optionKeys,
    required this.blankValues,
    required this.text,
    required this.explanation,
    required this.confidence,
  });

  final String problemId;
  final int problemType;

  /// answered / uncertain / unsupported
  final String status;
  final List<String> optionKeys;
  final List<String> blankValues;
  final String text;
  final String explanation;
  final double confidence;

  bool get usable => status == 'answered';

  String get summary {
    if (ProblemType.isChoice(problemType)) return optionKeys.join('、');
    if (problemType == ProblemType.blank) return blankValues.join(' / ');
    return text;
  }

  AnswerDraft toDraft({List<String>? currentBlanks}) {
    return AnswerDraft(
      optionKeys: optionKeys.toSet(),
      blanks: blankValues.isEmpty ? (currentBlanks ?? const <String>[]) : blankValues,
      text: text,
    );
  }
}

/// 课堂里的一道题：题目 + 课件页序 + 开放状态 + 草稿。
class QuizItem {
  QuizItem({
    required this.problem,
    required this.pageNumber,
    this.slideId,
    this.slideIndex0 = 0,
    this.slideImage,
    this.unlocked = false,
    this.openDtMs,
    this.limitSeconds,
    this.extendSeconds = 0,
    AnswerDraft? draft,
    this.aiSuggestion,
    this.submitted = false,
    this.submittedViaRetry = false,
    this.closed = false,
    this.fillEpoch = 0,
  }) : draft = draft ?? AnswerDraft();

  final Problem problem;
  final int pageNumber;
  final String? slideId;
  final int slideIndex0;
  final String? slideImage;
  final bool unlocked;

  /// 题目开放事件的毫秒时间，补交时需要原值。
  final int? openDtMs;
  final int? limitSeconds;
  final int extendSeconds;
  AnswerDraft draft;
  AiSuggestion? aiSuggestion;
  bool submitted;
  bool submittedViaRetry;

  /// 老师已经翻到下一题/结束放映/下课：这道题不再"进行中"。
  ///
  /// 雨课堂的开放事件经常不带 dt，导致算不出截止时间，
  /// 之前所有题永远显示"进行中"；用这个标记纠正状态。
  bool closed;

  /// 每次由程序（AI 填入 / 自动提交）改写草稿时递增，输入框据此重建。
  final int fillEpoch;

  int get totalSeconds => (limitSeconds ?? 0) + extendSeconds;

  bool get hasLimit => limitSeconds != null;

  DateTime? get deadline {
    if (openDtMs == null || limitSeconds == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(openDtMs! + totalSeconds * 1000);
  }

  Duration? get remaining {
    final end = deadline;
    if (end == null) return null;
    final diff = end.difference(DateTime.now());
    return diff.isNegative ? Duration.zero : diff;
  }

  bool get expired => deadline != null && !DateTime.now().isBefore(deadline!);

  /// 是否应该走补交接口。
  ///
  /// 只按时限判断：原版的 `expired()` 也是这个规则，而补交接口需要原始开题时间，
  /// 用"老师换了下一题"这种推断去触发补交，容易把还在时限内的题错误地走补交。
  bool get shouldRetry => expired;

  /// 是否已经不可能再当前作答（用于界面状态与漏题统计）。
  bool get finishedForMe => closed || expired;

  QuizItem copyWith({
    bool? unlocked,
    int? openDtMs,
    int? limitSeconds,
    int? extendSeconds,
    AnswerDraft? draft,
    AiSuggestion? aiSuggestion,
    bool? submitted,
    bool? submittedViaRetry,
    bool? closed,
    int? fillEpoch,
  }) {
    return QuizItem(
      problem: problem,
      pageNumber: pageNumber,
      slideId: slideId,
      slideIndex0: slideIndex0,
      slideImage: slideImage,
      unlocked: unlocked ?? this.unlocked,
      openDtMs: openDtMs ?? this.openDtMs,
      limitSeconds: limitSeconds ?? this.limitSeconds,
      extendSeconds: extendSeconds ?? this.extendSeconds,
      draft: draft ?? this.draft,
      aiSuggestion: aiSuggestion ?? this.aiSuggestion,
      submitted: submitted ?? this.submitted,
      submittedViaRetry: submittedViaRetry ?? this.submittedViaRetry,
      closed: closed ?? this.closed,
      fillEpoch: fillEpoch ?? this.fillEpoch,
    );
  }
}
