import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../core/http.dart';
import '../models/presentation.dart';
import '../models/quiz.dart';
import '../state/ai.dart';

/// 历史课件里的一页题目（页码从 1 开始）。
class SlideProblem {
  SlideProblem(this.page, this.problem);

  final int page;
  final Problem problem;
}

/// 从课件页面里收集题目：题目接口随课件一起返回，带页码。
List<SlideProblem> slideProblemsOf(Presentation presentation) {
  final out = <SlideProblem>[];
  for (var i = 0; i < presentation.slides.length; i++) {
    final problem = presentation.slides[i].problem;
    if (problem != null) out.add(SlideProblem(i + 1, problem));
  }
  return out;
}

String plainText(String html) =>
    html.replaceAll(RegExp(r'<[^>]+>'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

/// 历史课件的「全部题目」列表，体验对齐课堂里的 QuizListSheet。
class HistoryQuizListSheet extends StatelessWidget {
  const HistoryQuizListSheet({super.key, required this.problems, this.http});

  final List<SlideProblem> problems;

  /// 用于下载题干图片给 AI 看图分析。
  final RainHttp? http;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.95,
      builder: (context, scrollController) => ListView(
        controller: scrollController,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text('全部题目（${problems.length}）', style: theme.textTheme.titleMedium),
          ),
          if (problems.isEmpty)
            const ListTile(
              leading: Icon(Icons.info_outline),
              title: Text('这份课件里没有识别到题目'),
              subtitle: Text('题目信息一般随历史课件一起返回'),
            ),
          ...problems.map((entry) {
            final problem = entry.problem;
            return ListTile(
              leading: CircleAvatar(
                radius: 20,
                backgroundColor: theme.colorScheme.primaryContainer,
                child: Text('P${entry.page}', style: const TextStyle(fontSize: 11)),
              ),
              title: Text(
                '${ProblemType.label(problem.problemType)} · 第 ${entry.page} 页',
                style: theme.textTheme.titleSmall,
              ),
              subtitle: Text(
                plainText(problem.body).isNotEmpty
                    ? plainText(problem.body)
                    : (problem.cover != null && problem.cover!.isNotEmpty ? '图片题目' : '（无文字题干）'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => HistoryProblemDetailSheet(entry: entry, http: http),
              ),
            );
          }),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// 历史题目详情：只读展示题干/选项，并可让 AI 做题解析（不能提交）。
class HistoryProblemDetailSheet extends StatefulWidget {
  const HistoryProblemDetailSheet({super.key, required this.entry, this.http});

  final SlideProblem entry;
  final RainHttp? http;

  @override
  State<HistoryProblemDetailSheet> createState() => _HistoryProblemDetailSheetState();
}

class _HistoryProblemDetailSheetState extends State<HistoryProblemDetailSheet> {
  bool _analyzing = false;
  String? _error;
  AiSuggestion? _suggestion;

  Future<void> _analyze() async {
    final config = AiConfig.load();
    if (!config.configured) {
      setState(() => _error = '请先在设置里配置 AI 答题（接口与模型）');
      return;
    }
    setState(() {
      _analyzing = true;
      _error = null;
    });
    try {
      // 历史接口的题目文字经常为空，题干是一张 cover 图：下载后一起交给 AI 看图。
      String? imageBase64;
      final cover = widget.entry.problem.cover;
      final http = widget.http;
      if (cover != null && cover.isNotEmpty && http != null) {
        try {
          final bytes = await http.bytes(cover);
          var decoded = img.decodeImage(bytes);
          if (decoded != null) {
            if (decoded.width > 1280) {
              decoded = img.copyResize(decoded, width: 1280, interpolation: img.Interpolation.linear);
            }
            imageBase64 = base64Encode(img.encodeJpg(decoded, quality: 82));
          }
        } catch (_) {}
      }
      final suggestion = await AiClient.analyze(
        config: config,
        problem: widget.entry.problem,
        imageBase64: imageBase64,
      );
      if (!mounted) return;
      setState(() {
        _analyzing = false;
        _suggestion = suggestion;
        if (!suggestion.usable) {
          _error = suggestion.status == 'uncertain' ? 'AI 不确定答案，请自行判断' : 'AI 认为无法作答';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _analyzing = false;
        _error = 'AI 分析失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final problem = widget.entry.problem;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.75,
          maxChildSize: 0.95,
          builder: (context, scrollController) => ListView(
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              Row(
                children: [
                  Text(
                    '${ProblemType.label(problem.problemType)} · 第 ${widget.entry.page} 页',
                    style: theme.textTheme.titleMedium,
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (plainText(problem.body).isNotEmpty)
                SelectableText(plainText(problem.body), style: theme.textTheme.bodyLarge),
              if (problem.cover != null && problem.cover!.isNotEmpty) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(
                    problem.cover!,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('题干图片加载失败'),
                    ),
                  ),
                ),
              ],
              if (problem.options.isNotEmpty) ...[
                const SizedBox(height: 10),
                ...problem.options.map(
                  (option) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: SelectableText(
                      '${option.key}. ${plainText(option.value)}',
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ),
              ],
              if (problem.blanks.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('共 ${problem.blanks.length} 个空', style: theme.textTheme.bodySmall),
              ],
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  onPressed: _analyzing ? null : _analyze,
                  icon: _analyzing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_awesome, size: 18),
                  label: Text(_analyzing ? '分析中…' : 'AI 分析这道题'),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
              ],
              if (_suggestion != null && _suggestion!.usable) ...[
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('AI 答案：${_suggestion!.summary}', style: theme.textTheme.titleSmall),
                        if (_suggestion!.explanation.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(_suggestion!.explanation, style: theme.textTheme.bodySmall),
                        ],
                        const SizedBox(height: 6),
                        Text(
                          '置信度 ${(_suggestion!.confidence * 100).round()}%',
                          style: theme.textTheme.labelSmall,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                '历史课件仅供查看，不能提交答案。',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
