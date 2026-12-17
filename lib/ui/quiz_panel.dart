import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import '../api/slides.dart';
import '../core/errors.dart';
import '../models/presentation.dart';
import '../models/quiz.dart';
import '../state/accounts.dart';
import '../state/ai.dart';
import '../state/classroom.dart';
import '../state/sync.dart';
import 'widgets.dart';
import '../core/log.dart';

/// 题目列表：显示每道题所在的 PPT 页码、开放状态和 AI 缓存情况。
class QuizListSheet extends StatelessWidget {
  const QuizListSheet({super.key, required this.controller});

  final ClassroomController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final items = controller.items;
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          maxChildSize: 0.95,
          builder: (context, scrollController) => ListView(
            controller: scrollController,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Row(
                  children: [
                    Text('全部题目（${items.length}）', style: theme.textTheme.titleMedium),
                    const Spacer(),
                    if (controller.autoSubmitTarget != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: ActionChip(
                          avatar: const Icon(Icons.timer_outlined, size: 16),
                          label: Text('${controller.autoSubmitRemainingSeconds ?? 0}s 后自动交'),
                          onPressed: controller.cancelAutoSubmit,
                        ),
                      ),
                    if (controller.prefetching)
                      Text(
                        '分析中 ${controller.prefetchDone}/${controller.prefetchTotal}',
                        style: theme.textTheme.bodySmall,
                      )
                    else
                      TextButton.icon(
                        onPressed: controller.prefetchAll,
                        icon: const Icon(Icons.auto_awesome, size: 18),
                        label: const Text('提前分析全部'),
                      ),
                  ],
                ),
              ),
              if (items.isEmpty)
                const ListTile(
                  leading: Icon(Icons.info_outline),
                  title: Text('这份课件里没有题目'),
                  subtitle: Text('题目出现后会在这里显示，并带上 PPT 页码'),
                ),
              ...items.map((item) {
                final cached = item.aiSuggestion;
                return ListTile(
                  leading: CircleAvatar(
                    radius: 20,
                    backgroundColor: item.unlocked
                        ? theme.colorScheme.primaryContainer
                        : theme.colorScheme.surfaceContainerHighest,
                    child: Text('P${item.pageNumber}', style: const TextStyle(fontSize: 11)),
                  ),
                  title: Text(
                    '${ProblemType.label(item.problem.problemType)} · 第 ${item.pageNumber} 页',
                    style: theme.textTheme.titleSmall,
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.problem.body.replaceAll(RegExp(r'<[^>]+>'), ' ').trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _statusChip(item),
                          if (cached != null)
                            Chip(
                              label: Text(cached.usable ? 'AI 已缓存' : 'AI 无法作答'),
                              visualDensity: VisualDensity.compact,
                              avatar: const Icon(Icons.smart_toy_outlined, size: 14),
                            ),
                          if (item.draft.isEmpty == false)
                            const Chip(label: Text('有草稿'), visualDensity: VisualDensity.compact),
                        ],
                      ),
                    ],
                  ),
                  onTap: () => showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => QuizDetailSheet(controller: controller, problemId: item.problem.problemId),
                  ),
                );
              }),
              const SizedBox(height: 24),
            ],
          ),
        );
      },
    );
  }

  Widget _statusChip(QuizItem item) {
    if (item.submitted) {
      return Chip(
        label: Text(item.submittedViaRetry ? '已补交' : '已提交'),
        visualDensity: VisualDensity.compact,
        avatar: const Icon(Icons.check_circle, size: 14),
      );
    }
    if (item.unlocked) {
      if (item.expired) {
        return Chip(
          label: Text(item.openDtMs != null ? '已结束（可补交）' : '已结束'),
          visualDensity: VisualDensity.compact,
          avatar: const Icon(Icons.lock_clock, size: 14),
        );
      }
      if (item.closed) {
        return const Chip(
          label: Text('已结束'),
          visualDensity: VisualDensity.compact,
          avatar: Icon(Icons.lock_clock, size: 14),
        );
      }
      final remaining = item.remaining;
      return Chip(
        label: Text(remaining == null ? '进行中 · 时限未提供' : '进行中 ${formatCountdown(remaining)}'),
        visualDensity: VisualDensity.compact,
        avatar: const Icon(Icons.timer_outlined, size: 14),
      );
    }
    return const Chip(
      label: Text('未开放'),
      visualDensity: VisualDensity.compact,
      avatar: Icon(Icons.lock_outline, size: 14),
    );
  }
}

/// 单题面板：作答、AI 分析（未开放也能分析）、提交 / 补交、同步。
class QuizDetailSheet extends StatefulWidget {
  const QuizDetailSheet({super.key, required this.controller, required this.problemId});

  final ClassroomController controller;
  final String problemId;

  @override
  State<QuizDetailSheet> createState() => _QuizDetailSheetState();
}

class _QuizDetailSheetState extends State<QuizDetailSheet> {
  final ImagePicker _picker = ImagePicker();
  bool _analyzing = false;
  bool _submitting = false;
  bool _uploading = false;
  String? _error;

  QuizItem? get _item => widget.controller.itemByProblemId(widget.problemId);

  /// 用于在「AI 填入」时重建输入框；手打不会改变它，所以不会打断光标。
  String _fillKey(QuizItem item) => '${item.problem.problemId}-${item.fillEpoch}';

  Future<void> _analyze() async {
    final item = _item;
    if (item == null) return;
    final config = AiConfig.load();
    if (!config.configured) {
      setState(() => _error = '请先在「我的 → AI 答题配置」里填写接口与模型');
      return;
    }
    setState(() {
      _analyzing = true;
      _error = null;
    });
    try {
      final suggestion = await widget.controller.analyze(item, configOverride: config);
      if (!mounted) return;
      setState(() {
        _analyzing = false;
        if (!suggestion.usable) {
          _error = suggestion.status == 'uncertain' ? 'AI 不确定答案，请自行判断' : 'AI 认为无法作答';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _analyzing = false;
        _error = e is RainException ? e.message : '$e';
      });
    }
  }

  Future<void> _submit() async {
    final item = _item;
    if (item == null) return;
    final validation = item.draft.validate(item.problem);
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    if (item.shouldRetry) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('补交答案'),
          content: const Text('本题作答时间已结束，将使用原题目时间补交。是否继续？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('确认补交')),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final error = await widget.controller.submit(item);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _submitting = false;
        _error = error;
      });
      return;
    }
    await _runSync(item);
    if (!mounted) return;
    setState(() => _submitting = false);
    if (Navigator.of(context).canPop()) Navigator.pop(context);
  }

  Future<void> _runSync(QuizItem item) async {
    final user = AccountStore.instance.current;
    if (user == null) return;
    final settings = SyncSettings.load(user);
    if (!settings.syncAnswer) {
      Log.i('同步答题：未开启（设置 → 请求与同步 → 同步提交答案）');
      return;
    }
    final targets = settings.targets(user, AccountStore.instance.othersOn(user.server));
    if (targets.isEmpty) {
      Log.w('同步答题：没有目标账号（同服务器只有当前账号，或未选择）');
      if (mounted) showMessage(context, '没有可同步的账号：需要在设置里选择其它账号');
      return;
    }
    Log.i('同步答题：目标 ${targets.length} 个账号（${targets.map((e) => e.name).join('、')}）');
    final results = await SyncRunner.syncAnswer(
      targets: targets,
      item: item,
      draft: item.draft,
      lessonId: widget.controller.lessonId,
      settings: settings,
    );
    if (!mounted) return;
    final ok = results.where((e) => e.ok).length;
    final failed = results.length - ok;
    showMessage(
      context,
      failed == 0 ? '同步答题完成：$ok 个账号' : '同步答题：成功 $ok，失败 $failed',
    );
  }

  Future<void> _pickImage() async {
    final item = _item;
    if (item == null) return;
    final picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null) return;
    setState(() {
      _uploading = true;
      _error = null;
    });
    try {
      final raw = await picked.readAsBytes();
      final decoded = img.decodeImage(raw);
      if (decoded == null) throw RainException('无法解析这张图片');
      final resized = decoded.width > 2048
          ? img.copyResize(decoded, width: 2048, interpolation: img.Interpolation.linear)
          : decoded;
      final bytes = Uint8List.fromList(img.encodeJpg(resized, quality: 85));
      final image = await uploadAnswerImage(
        widget.controller.http,
        uid: widget.controller.user.uid,
        bytes: bytes,
        fileName: 'answer_${DateTime.now().millisecondsSinceEpoch}.jpg',
      );
      final current = _item;
      if (current == null) return;
      final images = [...current.draft.images, image];
      widget.controller.setDraft(
        widget.problemId,
        current.draft.copyWith(images: images),
      );
    } catch (e) {
      if (mounted) setState(() => _error = e is RainException ? e.message : '$e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final item = _item;
        if (item == null) {
          return const SizedBox(height: 200, child: Center(child: Text('题目已不存在')));
        }
        final problem = item.problem;
        final suggestion = item.aiSuggestion;
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.85,
          maxChildSize: 0.95,
          builder: (context, scrollController) => ListView(
            controller: scrollController,
            padding: EdgeInsets.only(
              left: 16,
              right: 16,
              top: 12,
              bottom: MediaQuery.of(context).viewInsets.bottom + 24,
            ),
            children: [
              Row(
                children: [
                  Chip(label: Text('第 ${item.pageNumber} 页'), visualDensity: VisualDensity.compact),
                  const SizedBox(width: 6),
                  Chip(
                    label: Text(ProblemType.label(problem.problemType)),
                    visualDensity: VisualDensity.compact,
                  ),
                  const Spacer(),
                  IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                ],
              ),
              if (item.unlocked && item.remaining != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: LinearProgressIndicator(
                    value: item.totalSeconds == 0
                        ? 0
                        : item.remaining!.inSeconds / item.totalSeconds,
                    minHeight: 4,
                  ),
                ),
              Text.rich(htmlToTextSpan(problem.body, style: theme.textTheme.titleMedium)),
              const SizedBox(height: 12),
              ..._buildAnswerArea(item, theme),
              if (suggestion != null) _buildAiCard(item, suggestion, theme),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: _analyzing ? null : _analyze,
                    icon: _analyzing
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.smart_toy_outlined),
                    label: Text(suggestion == null ? 'AI 分析' : '重新分析'),
                  ),
                  const SizedBox(width: 8),
                  if (suggestion != null && suggestion.usable)
                    OutlinedButton.icon(
                      onPressed: () => widget.controller.fillAiDraft(item),
                      icon: const Icon(Icons.playlist_add_check),
                      label: const Text('填入答案'),
                    ),
                  const Spacer(),
                  FilledButton(
                    onPressed: _submitting || item.submitted ? null : _submit,
                    child: Text(
                      item.submitted
                          ? '已提交'
                          : (item.shouldRetry ? '补交答案' : '提交答案'),
                    ),
                  ),
                ],
              ),
              if (!item.unlocked)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '本题还没开放，可以先做 AI 分析；开启「开放时自动提交」后会在老师开题时自动填入并提交。',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _buildAnswerArea(QuizItem item, ThemeData theme) {
    final problem = item.problem;
    final draft = item.draft;
    switch (problem.problemType) {
      case ProblemType.single:
      case ProblemType.vote:
      case ProblemType.judge:
        return problem.options.map((option) {
          final selected = draft.optionKeys.contains(option.key);
          return RadioListTile<String>(
            value: option.key,
            groupValue: selected ? option.key : null,
            onChanged: (_) => widget.controller.setDraft(
              problem.problemId,
              draft.copyWith(optionKeys: {option.key}),
            ),
            title: Text.rich(htmlToTextSpan('${option.key}. ${option.value}', style: theme.textTheme.bodyMedium)),
            dense: true,
          );
        }).toList();
      case ProblemType.multiple:
        return problem.options.map((option) {
          final selected = draft.optionKeys.contains(option.key);
          return CheckboxListTile(
            value: selected,
            onChanged: (value) {
              final keys = {...draft.optionKeys};
              if (value == true) {
                keys.add(option.key);
              } else {
                keys.remove(option.key);
              }
              widget.controller.setDraft(problem.problemId, draft.copyWith(optionKeys: keys));
            },
            title: Text.rich(htmlToTextSpan('${option.key}. ${option.value}', style: theme.textTheme.bodyMedium)),
            dense: true,
          );
        }).toList();
      case ProblemType.blank:
        final count = problem.blanks.isEmpty ? 1 : problem.blanks.length;
        final values = List<String>.from(draft.blanks);
        while (values.length < count) {
          values.add('');
        }
        return List.generate(count, (index) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextFormField(
              // key 变化时才重建输入框，避免每次输入都被 setDraft 打断光标。
              key: ValueKey('blank-${_fillKey(item)}-$index'),
              initialValue: values[index],
              decoration: InputDecoration(
                labelText: '第 ${index + 1} 空',
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (value) {
                final current = _item;
                if (current == null) return;
                final next = List<String>.from(current.draft.blanks);
                while (next.length < count) {
                  next.add('');
                }
                next[index] = value;
                widget.controller.setDraft(problem.problemId, current.draft.copyWith(blanks: next));
              },
            ),
          );
        });
      case ProblemType.subjective:
        return [
          TextFormField(
            key: ValueKey('text-${_fillKey(item)}'),
            initialValue: draft.text,
            minLines: 3,
            maxLines: 8,
            decoration: const InputDecoration(
              labelText: '文字答案',
              border: OutlineInputBorder(),
            ),
            onChanged: (value) {
              final current = _item;
              if (current == null) return;
              widget.controller.setDraft(problem.problemId, current.draft.copyWith(text: value));
            },
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ...draft.images.map(
                (image) => Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: RemoteImage(image.thumbUrl, width: 72, height: 72, fit: BoxFit.cover),
                    ),
                    Positioned(
                      right: 0,
                      top: 0,
                      child: GestureDetector(
                        onTap: () {
                          final images = draft.images.where((e) => e != image).toList();
                          widget.controller.setDraft(problem.problemId, draft.copyWith(images: images));
                        },
                        child: const CircleAvatar(radius: 10, child: Icon(Icons.close, size: 12)),
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: _uploading ? null : _pickImage,
                icon: _uploading
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.image_outlined),
                label: const Text('添加图片'),
              ),
            ],
          ),
        ];
      default:
        return [const Text('该题型暂不支持作答')];
    }
  }

  Widget _buildAiCard(QuizItem item, AiSuggestion suggestion, ThemeData theme) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 12),
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.smart_toy_outlined, size: 18),
                const SizedBox(width: 6),
                Text(
                  suggestion.usable ? 'AI 建议' : 'AI 结果不可用',
                  style: theme.textTheme.titleSmall,
                ),
                const Spacer(),
                Text('置信度 ${(suggestion.confidence * 100).toStringAsFixed(0)}%',
                    style: theme.textTheme.bodySmall),
              ],
            ),
            const SizedBox(height: 6),
            Text(suggestion.usable ? suggestion.summary : suggestion.status),
            if (suggestion.explanation.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(suggestion.explanation, style: theme.textTheme.bodySmall),
            ],
          ],
        ),
      ),
    );
  }
}
