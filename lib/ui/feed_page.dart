import 'package:flutter/material.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../api/courses.dart';
import '../api/feed.dart';
import '../api/lesson.dart';
import '../core/errors.dart';
import '../core/http.dart';
import '../export/slide_export.dart';
import '../models/credential.dart';
import '../models/feed.dart';
import '../models/presentation.dart';
import '../state/accounts.dart';
import '../state/credentials.dart';
import 'classroom_page.dart';
import 'history_quiz.dart';
import 'slide_viewer_page.dart';
import 'login_page.dart';
import 'widgets.dart';

class FeedPage extends StatefulWidget {
  const FeedPage({super.key});

  @override
  State<FeedPage> createState() => _FeedPageState();
}

class _FeedPageState extends State<FeedPage> {
  final List<FeedItem> _items = [];
  String? _cursor;
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;
  int _typeFilter = 0; // 0 全部，14 课堂，5 作业

  /// 每条课堂动态的签到状态，key 用 lessonId。
  final Map<String, SignState> _signStates = {};
  final Map<String, DateTime> _signFetchedAt = {};

  Future<void> _refreshSignStates(List<FeedItem> items) async {
    final user = AccountStore.instance.current;
    if (user == null) return;
    final targets = items.where((e) => e.isLesson).where((e) {
      final at = _signFetchedAt[e.coursewareId];
      return at == null || DateTime.now().difference(at).inMinutes > 10;
    }).toList();
    if (targets.isEmpty) return;

    final http = await RainHttp.forUser(user.server, user.uid);
    // 控制并发，避免一次十条详情请求把服务端打挂（它本来就容易 500）。
    for (var i = 0; i < targets.length; i += 3) {
      final chunk = targets.skip(i).take(3).toList();
      await Future.wait(chunk.map((item) async {
        try {
          final report = await fetchLessonReport(http, user.uid, item.coursewareId);
          _signStates[item.coursewareId] =
              report.signed == true ? SignState.signed : SignState.absent;
        } catch (_) {
          _signStates[item.coursewareId] = SignState.unknown;
        }
        _signFetchedAt[item.coursewareId] = DateTime.now();
      }));
      if (!mounted) return;
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    AccountStore.instance.revision.addListener(_onAccountChanged);
    _reload();
  }

  @override
  void dispose() {
    AccountStore.instance.revision.removeListener(_onAccountChanged);
    super.dispose();
  }

  void _onAccountChanged() {
    if (!mounted) return;
    _items.clear();
    _cursor = null;
    _hasMore = true;
    _reload();
  }

  Future<void> _reload() async {
    final user = AccountStore.instance.current;
    if (user == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final http = await RainHttp.forUser(user.server, user.uid);
      final page = await fetchFeed(
        http,
        uid: user.uid,
        types: _typeFilter == 0 ? const [] : [_typeFilter],
      );
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(page.items);
        _cursor = page.nextCursor;
        _hasMore = page.hasMore;
        _loading = false;
      });
      // 列表出来后异步补签到状态，不阻塞首屏。
      _refreshSignStates(_items);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _loadMore() async {
    final user = AccountStore.instance.current;
    final cursor = _cursor;
    if (user == null || cursor == null || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final http = await RainHttp.forUser(user.server, user.uid);
      final page = await fetchFeed(
        http,
        uid: user.uid,
        searchAfter: cursor,
        types: _typeFilter == 0 ? const [] : [_typeFilter],
      );
      if (!mounted) return;
      final existingIds = _items.map((e) => e.id).toSet();
      final nextCursor = page.nextCursor;
      setState(() {
        _items.addAll(page.items.where((e) => !existingIds.contains(e.id)));
        // 游标没有前进就停止，避免重复请求同一页。
        _hasMore = page.hasMore && nextCursor != cursor;
        _cursor = _hasMore ? nextCursor : null;
        _loadingMore = false;
      });
      _refreshSignStates(_items);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
        _error = '$e';
      });
    }
  }

  Future<void> _openItem(FeedItem item) async {
    if (!item.isLesson) {
      showMessage(context, '${item.typeLabel}：${item.title}（暂只展示摘要）');
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => LessonReportSheet(item: item),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = AccountStore.instance.current;
    if (user == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('动态')),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('登录后查看课堂动态'),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const LoginPage()),
                ),
                child: const Text('登录'),
              ),
            ],
          ),
        ),
      );
    }

    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('动态'),
        actions: [
          PopupMenuButton<int>(
            initialValue: _typeFilter,
            onSelected: (value) {
              setState(() => _typeFilter = value);
              _reload();
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 0, child: Text('全部类型')),
              PopupMenuItem(value: 14, child: Text('只看课堂')),
              PopupMenuItem(value: 5, child: Text('只看作业')),
            ],
          ),
          IconButton(onPressed: _reload, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _reload,
        child: ListView.builder(
          itemCount: _items.length + 2,
          itemBuilder: (context, index) {
            if (index == 0) {
              if (_loading) return const LinearProgressIndicator();
              if (_error != null) {
                return ListTile(title: Text(_error!), trailing: TextButton(onPressed: _reload, child: const Text('重试')));
              }
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                child: Row(
                  children: [
                    Icon(Icons.check_circle, size: 13, color: const Color(0xFF2E7D32)),
                    const SizedBox(width: 3),
                    Text('已签到', style: theme.textTheme.labelSmall),
                    const SizedBox(width: 12),
                    Icon(Icons.cancel, size: 13, color: const Color(0xFFC62828)),
                    const SizedBox(width: 3),
                    Text('未签到', style: theme.textTheme.labelSmall),
                    const SizedBox(width: 12),
                    Icon(Icons.help, size: 13, color: const Color(0xFFF9A825)),
                    const SizedBox(width: 3),
                    Text('状态未知', style: theme.textTheme.labelSmall),
                  ],
                ),
              );
            }
            if (index == _items.length + 1) {
              if (_loadingMore) return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
              if (_items.isEmpty) return const ListTile(title: Text('还没有动态'));
              if (!_hasMore) return const Padding(padding: EdgeInsets.all(16), child: Center(child: Text('没有更多了')));
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: OutlinedButton(onPressed: _loadMore, child: const Text('加载更多')),
                ),
              );
            }
            final item = _items[index - 1];
            return Card(
              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: ListTile(
                leading: _signBadge(item, theme),
                title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  '${item.courseLabel}${item.classroomName == null ? '' : ' · ${item.classroomName}'}\n'
                  '${formatDateTime(item.createTime)}',
                ),
                isThreeLine: true,
                trailing: item.isLesson ? const Icon(Icons.chevron_right) : null,
                onTap: () => _openItem(item),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 课堂动态用签到状态做标识；作业等其它类型保持原来的字母。
  Widget _signBadge(FeedItem item, ThemeData theme) {
    if (!item.isLesson) {
      return CircleAvatar(
        backgroundColor: theme.colorScheme.surfaceContainerHighest,
        child: Text(item.typeLabel.characters.first, style: const TextStyle(fontSize: 12)),
      );
    }
    final state = _signStates[item.coursewareId] ?? SignState.loading;
    final (Color color, IconData icon, String label) = switch (state) {
      SignState.signed => (const Color(0xFF2E7D32), Icons.check_rounded, '已签到'),
      SignState.absent => (const Color(0xFFC62828), Icons.close_rounded, '未签到'),
      SignState.unknown => (const Color(0xFFF9A825), Icons.question_mark_rounded, '签到状态未知'),
      SignState.loading => (theme.colorScheme.outline, Icons.more_horiz_rounded, '正在查询签到状态'),
    };
    return Tooltip(
      message: label,
      child: CircleAvatar(
        backgroundColor: color.withValues(alpha: 0.14),
        child: Icon(icon, color: color, size: 22),
      ),
    );
  }
}

/// 动态列表里的签到状态。
enum SignState { loading, signed, absent, unknown }

/// 历史课堂详情：签到状态 + 课件列表 + 历史课件查看。
class LessonReportSheet extends StatefulWidget {
  const LessonReportSheet({super.key, required this.item});

  final FeedItem item;

  @override
  State<LessonReportSheet> createState() => _LessonReportSheetState();
}

class _LessonReportSheetState extends State<LessonReportSheet> {
  LessonReport? _report;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool _degraded = false;
  bool _lessonOn = false;
  ClassroomCredential? _credential;

  Future<void> _load() async {
    final user = AccountStore.instance.current;
    if (user == null) return;
    setState(() {
      _loading = true;
      _error = null;
      _degraded = false;
      _lessonOn = false;
    });
    final http = await RainHttp.forUser(user.server, user.uid);
    // 本机若已有这堂课的凭证，可以直接进实时课堂看课件。
    _credential = await CredentialStore.get(user.server, user.uid, widget.item.coursewareId);
    if (mounted && _credential != null) setState(() {});
    try {
      final report = await fetchLessonReport(http, user.uid, widget.item.coursewareId);
      if (!mounted) return;
      setState(() {
        _report = report;
        _loading = false;
      });
    } catch (e) {
      // 报告接口挂了就降级用课堂信息，至少让课件还能打开。
      try {
        final fallback = await fetchLessonReportFallback(http, user.uid, widget.item.coursewareId);
        if (!mounted) return;
        setState(() {
          _report = fallback;
          _degraded = true;
          _loading = false;
          _error = '报告接口不可用：${e is RainException ? e.message : e}';
        });
      } catch (inner) {
        if (!mounted) return;
        // 50030 LESSON_ON：课堂正在进行，历史报告接口本来就不给数据。
        final on = inner is RainException &&
            (inner.code == 50030 || inner.message.contains('LESSON_ON'));
        setState(() {
          _loading = false;
          _lessonOn = on;
          _error = on
              ? '这堂课正在进行中，历史报告在课堂期间不可用。'
              : '${inner is RainException ? inner.message : inner}';
        });
      }
    }
  }

  /// 课堂进行中：直接签到入课，走实时课堂。
  Future<void> _enterLiveLesson() async {
    final user = AccountStore.instance.current;
    if (user == null) return;
    try {
      final http = await RainHttp.forUser(user.server, user.uid);
      final result = await checkinLesson(http, uid: user.uid, lessonId: widget.item.coursewareId);
      final credential = ClassroomCredential(
        server: user.server,
        uid: user.uid,
        lessonId: widget.item.coursewareId,
        bearer: result.bearer,
        lessonToken: result.lessonToken,
        lessonName: widget.item.title,
        courseName: widget.item.courseName,
        savedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await CredentialStore.save(credential);
      if (!mounted) return;
      Navigator.of(context).pop();
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => ClassroomPage(credential: credential)),
      );
    } catch (e) {
      if (!mounted) return;
      showMessage(context, e is RainException ? e.message : '$e');
    }
  }

  Future<void> _openPresentation(LessonPresentationSummary summary) async {
    final user = AccountStore.instance.current;
    if (user == null) return;
    final http = await RainHttp.forUser(user.server, user.uid);
    try {
      var presentation = await fetchHistoryPresentation(
        http,
        user.uid,
        lessonId: widget.item.coursewareId,
        presentationId: summary.presentationId,
      );
      // 历史课件 ppt 接口不回 title（默认是“历史课件”）：用课堂报告的课件标题补上，
      // 这样导出 PPTX / ZIP 的文件名才是真实课件名。
      var title = summary.title.trim();
      if (title.isEmpty || title == '课件') title = widget.item.title.trim();
      if (title.isNotEmpty && title != presentation.title) {
        presentation = Presentation(
          title: title,
          width: presentation.width,
          height: presentation.height,
          slides: presentation.slides,
          presentationId: presentation.presentationId,
        );
      }
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => HistorySlidesPage(title: title.isEmpty ? presentation.title : title, presentation: presentation),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showMessage(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      builder: (context, controller) => ListView(
        controller: controller,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.item.title, style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  '${widget.item.courseName ?? ''} ${widget.item.teacher == null ? '' : '· ${widget.item.teacher}'}',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null && _lessonOn)
            Card(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              color: theme.colorScheme.primaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_error!, style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: _enterLiveLesson,
                      icon: const Icon(Icons.login),
                      label: const Text('签到并进入课堂'),
                    ),
                  ],
                ),
              ),
            ),
          if (_error != null && _degraded)
            Card(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              color: theme.colorScheme.tertiaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  '报告接口没有返回数据，已改用课堂信息显示，签到状态可能缺失。\n$_error',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ),
          if (_error != null && !_degraded && !_lessonOn)
            ListTile(
              title: Text(_error!),
              trailing: TextButton(onPressed: _load, child: const Text('重试')),
            ),
          if (_credential != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: () {
                    final credential = _credential!;
                    Navigator.of(context).pop();
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => ClassroomPage(credential: credential),
                      ),
                    );
                  },
                  icon: const Icon(Icons.slideshow_outlined),
                  label: const Text('进入实时课堂（用本机凭证看课件）'),
                ),
              ),
            ),
          if (_report != null) ...[
            ListTile(
              leading: Icon(
                _report!.signed == true ? Icons.check_circle : Icons.help_outline,
                color: _report!.signed == true ? Colors.green : null,
              ),
              title: Text(
                _report!.signed == true
                    ? '已签到'
                    : (_report!.finished ? '未签到' : '签到状态待确认'),
              ),
              subtitle: Text(
                _report!.signed == true
                    ? '${formatDateTime(_report!.checkInTimeMs == null ? null : DateTime.fromMillisecondsSinceEpoch(_report!.checkInTimeMs!))}'
                        ' ${_report!.checkInName ?? ''} ${_report!.checkInChannel ?? ''}'
                    : '本机没有该课堂凭证，这里只按报告展示',
              ),
            ),
            const SectionTitle('课件'),
            if (_report!.presentations.isEmpty)
              const ListTile(title: Text('这次课堂没有课件记录')),
            ..._report!.presentations.map(
              (summary) => ListTile(
                leading: const Icon(Icons.slideshow_outlined),
                title: Text(summary.title),
                subtitle: Text('${summary.totalCount ?? '-'} 页 · ${summary.problemCount ?? 0} 道题'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _openPresentation(summary),
              ),
            ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// 历史课件查看与导出。
class HistorySlidesPage extends StatefulWidget {
  const HistorySlidesPage({super.key, required this.title, required this.presentation});

  final String title;
  final Presentation presentation;

  @override
  State<HistorySlidesPage> createState() => _HistorySlidesPageState();
}

class _HistorySlidesPageState extends State<HistorySlidesPage> {
  int _page = 1;
  bool _scrollMode = false;
  bool _programmaticScroll = false;
  late final PageController _pageController = PageController();
  final ItemScrollController _itemScroll = ItemScrollController();
  final ItemPositionsListener _itemPositions = ItemPositionsListener.create();

  @override
  void initState() {
    super.initState();
    _itemPositions.itemPositions.addListener(_onScrollPositions);
  }

  @override
  void dispose() {
    _itemPositions.itemPositions.removeListener(_onScrollPositions);
    _pageController.dispose();
    super.dispose();
  }

  /// 卷轴模式手动滚动时同步页码。
  void _onScrollPositions() {
    if (_programmaticScroll || !_scrollMode) return;
    final positions = _itemPositions.itemPositions.value;
    if (positions.isEmpty) return;
    final top = positions.reduce((a, b) => a.itemLeadingEdge <= b.itemLeadingEdge ? a : b);
    final page = top.index + 1;
    if (page != _page && mounted) setState(() => _page = page);
  }

  /// 卷轴模式下滚动到指定页（按索引滚，懒加载也有效）。
  Future<void> _scrollToPage(int page) async {
    final total = widget.presentation.slides.length;
    if (total == 0 || !_itemScroll.isAttached) return;
    final index = (page - 1).clamp(0, total - 1);
    _programmaticScroll = true;
    try {
      await _itemScroll.scrollTo(
        index: index,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        alignment: 0,
      );
    } catch (_) {} finally {
      _programmaticScroll = false;
    }
  }

  /// 打开全屏查看器（历史课件没有老师页，跟随按钮会提示不可用）。
  Future<void> _openViewer(int page) async {
    final user = AccountStore.instance.current;
    final http = user == null ? null : await RainHttp.forUser(user.server, user.uid);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => SlideViewerPage(
          slides: widget.presentation.slides,
          initialPage: page,
          title: widget.title,
          http: http,
        ),
      ),
    );
  }

  /// 卷轴模式：所有页连续纵向排列，可自由滚动。
  Widget _buildScrollView(ThemeData theme) {
    final slides = widget.presentation.slides;
    final ratio = widget.presentation.width > 0 && widget.presentation.height > 0
        ? widget.presentation.width / widget.presentation.height
        : 16 / 9;
    return Container(
      color: theme.colorScheme.surfaceContainerLow,
      child: ScrollablePositionedList.builder(
        itemScrollController: _itemScroll,
        itemPositionsListener: _itemPositions,
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: slides.length,
        itemBuilder: (context, index) {
          return GestureDetector(
            onTap: () => _openViewer(index + 1),
            child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                AspectRatio(
                  aspectRatio: ratio,
                  child: ColoredBox(
                    color: theme.colorScheme.surface,
                    child: RemoteImage(
                      slides[index].bestImage,
                      fit: BoxFit.contain,
                      backgroundColor: theme.colorScheme.surface,
                    ),
                  ),
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  color: theme.colorScheme.surfaceContainerHighest,
                  child: Row(
                    children: [
                      Text(
                        '第 ${index + 1} / ${slides.length} 页',
                        style: theme.textTheme.labelSmall,
                      ),
                      const Spacer(),
                      if (slides[index].problem != null)
                        Text('有题目', style: theme.textTheme.labelSmall),
                    ],
                  ),
                ),
              ],
            ),
          ),
          );
        },
      ),
    );
  }

  void _jumpTo(int page) {
    final total = widget.presentation.slides.length;
    if (total == 0) return;
    final target = page.clamp(1, total);
    if (_scrollMode) {
      setState(() => _page = target);
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToPage(target));
      return;
    }
    if (!_pageController.hasClients) {
      setState(() => _page = target);
      return;
    }
    _pageController.jumpToPage(target - 1);
    setState(() => _page = target);
  }

  Future<void> _export({required bool pptx}) async {
    final user = AccountStore.instance.current;
    if (user == null) return;
    final http = await RainHttp.forUser(user.server, user.uid);
    final progress = ValueNotifier<String>('准备中…');
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(pptx ? '导出 PPTX' : '导出 ZIP'),
        content: ValueListenableBuilder<String>(
          valueListenable: progress,
          builder: (context, value, _) => Text(value),
        ),
      ),
    );
    try {
      Future<dynamic> download(String url) async {
        try {
          return await http.bytes(url);
        } catch (_) {
          return null;
        }
      }

      // 导出文件名用页面标题（真实课件名），不用接口里缺省成“历史课件”的 title
      final exportPresentation = widget.presentation.title == widget.title
          ? widget.presentation
          : Presentation(
              title: widget.title,
              width: widget.presentation.width,
              height: widget.presentation.height,
              slides: widget.presentation.slides,
              presentationId: widget.presentation.presentationId,
            );
      final path = pptx
          ? await SlideExporter.exportPptx(
              exportPresentation,
              (url) async => await download(url),
              onProgress: (done, total) => progress.value = '$done / $total 页',
            )
          : await SlideExporter.exportZip(
              exportPresentation,
              (url) async => await download(url),
              onProgress: (done, total) => progress.value = '$done / $total 页',
            );
      progress.value = '已保存到\n$path';
    } catch (e) {
      progress.value = '导出失败：$e';
    }
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final slides = widget.presentation.slides;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.title}（$_page/${slides.length}）'),
        actions: [
          IconButton(
            tooltip: '全部题目',
            onPressed: () async {
              final problems = slideProblemsOf(widget.presentation);
              final user = AccountStore.instance.current;
              final http = user == null ? null : await RainHttp.forUser(user.server, user.uid);
              if (!mounted) return;
              showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => HistoryQuizListSheet(problems: problems, http: http),
              );
            },
            icon: const Icon(Icons.quiz_outlined),
          ),
          IconButton(
            tooltip: _scrollMode ? '切换到翻页模式' : '切换到卷轴模式',
            onPressed: () {
              setState(() {
                _scrollMode = !_scrollMode;
              });
              if (_scrollMode) {
                WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToPage(_page));
              }
            },
            icon: Icon(_scrollMode ? Icons.view_carousel_outlined : Icons.view_agenda_outlined),
          ),
          PopupMenuButton<String>(
            onSelected: (value) => _export(pptx: value == 'pptx'),
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'pptx', child: Text('导出图片版 PPTX')),
              PopupMenuItem(value: 'zip', child: Text('导出图片 ZIP')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _scrollMode
                ? _buildScrollView(theme)
                : PageView.builder(
                    controller: _pageController,
                    itemCount: slides.length,
                    onPageChanged: (index) => setState(() => _page = index + 1),
                    itemBuilder: (context, index) => GestureDetector(
                      onTap: () => _openViewer(index + 1),
                      child: InteractiveViewer(
                        child: Center(
                          child: RemoteImage(
                            slides[index].bestImage,
                            fit: BoxFit.contain,
                            backgroundColor: theme.colorScheme.surface,
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
          SafeArea(
            top: false,
            child: PageNavBar(
              page: _page,
              total: slides.length,
              foregroundColor: theme.colorScheme.onSurface,
              onPrev: () => _jumpTo(_page - 1),
              onNext: () => _jumpTo(_page + 1),
              onJump: () async {
                final target = await showPageJumpDialog(context, slides.length, _page);
                if (target != null) _jumpTo(target);
              },
            ),
          ),
        ],
      ),
    );
  }
}
