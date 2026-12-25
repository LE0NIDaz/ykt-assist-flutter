import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/classroom_prefs.dart';
import '../core/http.dart';
import '../export/slide_export.dart';
import '../models/credential.dart';
import '../models/location.dart';
import '../models/presentation.dart';
import '../state/accounts.dart';
import '../state/classroom.dart';
import '../ui/widgets.dart';
import 'quiz_panel.dart';
import 'slide_viewer_page.dart';

class ClassroomPage extends StatefulWidget {
  const ClassroomPage({super.key, required this.credential, this.autoExitOnFinish = false});

  final ClassroomCredential credential;

  /// 自动进班打开的页面：检测到课堂结束后自动退回首页，继续等下一节。
  final bool autoExitOnFinish;

  @override
  State<ClassroomPage> createState() => _ClassroomPageState();
}

class _ClassroomPageState extends State<ClassroomPage> with WidgetsBindingObserver {
  ClassroomController? _controller;
  PageController? _pageController;

  /// 卷轴模式用按索引滚动，保证"跳到第 N 页"对懒加载列表也有效。
  final ItemScrollController _itemScroll = ItemScrollController();
  final ItemPositionsListener _itemPositions = ItemPositionsListener.create();

  String? _initError;

  /// 卷轴模式：所有页连续排列。
  bool _scrollMode = false;

  /// 程序自己触发的滚动期间，忽略位置回调，避免把页码改回去。
  bool _programmaticScroll = false;

  /// 课件首次加载后是否已把视图对齐到当前页。
  bool _initialJumpDone = false;

  /// 程序自己翻页期间，不要把 PageView 的回调当成用户操作。
  bool _suppressPageChange = false;

  /// 只有手指拖动（带 dragDetails 的滚动）才算手动翻页；恢复前台、布局重建、
  /// 程序跳页产生的滚动/页码回调都不能取消跟随。
  bool _userScrolling = false;

  /// 自动进班的页面已经因下课退出过（避免重复 pop）。
  bool _autoExited = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 课堂页允许横屏，退出时恢复。
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    if (ClassroomPrefs.keepScreenOn) {
      WakelockPlus.enable();
    }
    if (ClassroomPrefs.backgroundKeepAlive) {
      BackgroundKeepAlive.start();
    }
    _itemPositions.itemPositions.addListener(_onScrollPositions);
    _init();
  }

  Future<void> _init() async {
    final user = AccountStore.instance.current;
    if (user == null) {
      setState(() => _initError = '登录状态已失效');
      return;
    }
    final http = await RainHttp.forUser(user.server, user.uid);
    final controller = ClassroomController(
      http: http,
      user: user,
      credential: widget.credential,
    );
    controller.addListener(_onControllerChanged);
    setState(() {
      _controller = controller;
      _pageController = PageController(initialPage: controller.currentPage - 1);
    });
    await controller.start();
    controller.refreshLocation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      _controller?.handleAppResumed();
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    setState(() {});
    _syncFollow();
    final controller = _controller;
    if (controller == null) return;
    if (widget.autoExitOnFinish && controller.lessonFinished && !_autoExited) {
      _autoExited = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // 回到首页（同时关掉课堂上的弹窗/子页面），自动入课的定时器会继续等下一节。
        Navigator.of(context).popUntil((route) => route.isFirst);
      });
      return;
    }
    // 课件就绪时，PageView 还停在初始页，需要对齐到"我在第几页"。
    if (!_initialJumpDone && controller.presentationSettled) {
      _initialJumpDone = true;
      final target = controller.currentPage;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_scrollMode) {
          _scrollToPage(target);
          return;
        }
        final pageController = _pageController;
        if (pageController != null && pageController.hasClients) {
          pageController.jumpToPage(target - 1);
        } else {
          // PageView 还没挂载（这一帧才第一次构建），下一帧再试。
          _jumpPageViewWhenReady(target);
        }
      });
    }
  }

  /// PageView 尚未挂载时重试几帧，避免"页码对了但画面还在第一页"。
  void _jumpPageViewWhenReady(int target, {int attempt = 0}) {
    if (!mounted || attempt > 10) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pageController = _pageController;
      if (pageController != null && pageController.hasClients) {
        final current = pageController.page?.round() ?? 0;
        if (current != target - 1) pageController.jumpToPage(target - 1);
        return;
      }
      _jumpPageViewWhenReady(target, attempt: attempt + 1);
    });
  }


  // 扫码/图片扫码入口已移除（现在走 source 91 免扫码入课，主页 FAB 也保留扫码入口）。

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification && notification.dragDetails != null) {
      _userScrolling = true;
    } else if (notification is ScrollEndNotification) {
      _userScrolling = false;
    }
    return false;
  }

  /// 跟随老师的视图同步：只在开启跟随时生效。
  void _syncFollow() {
    final controller = _controller;
    if (controller == null || !controller.following) return;
    if (controller.presentation == null) return;
    final target = controller.currentPage;
    if (_scrollMode) {
      _scrollToPage(target);
      return;
    }
    final pageController = _pageController;
    if (pageController == null || !pageController.hasClients) return;
    if ((pageController.page?.round() ?? 0) == target - 1) return;
    _suppressPageChange = true;
    pageController.jumpToPage(target - 1);
    WidgetsBinding.instance.addPostFrameCallback((_) => _suppressPageChange = false);
  }

  /// 一次性定位到老师当前页（翻页模式跳页，卷轴模式滚过去）。
  Future<void> _locateTeacher() async {
    final controller = _controller;
    if (controller == null) return;
    controller.jumpToTeacher();
    final target = controller.currentPage;
    if (_scrollMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToPage(target));
      return;
    }
    final pageController = _pageController;
    if (pageController != null && pageController.hasClients) {
      await pageController.animateToPage(
        target - 1,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
  }

  /// 卷轴模式下滚动到指定的某一页（按索引滚，懒加载也有效）。
  Future<void> _scrollToPage(int page) async {
    final controller = _controller;
    final total = controller?.presentation?.slides.length ?? 0;
    if (total == 0) return;
    final index = (page - 1).clamp(0, total - 1);
    if (!_itemScroll.isAttached) return;
    _programmaticScroll = true;
    try {
      await _itemScroll.scrollTo(
        index: index,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        alignment: 0,
      );
    } catch (_) {
      // 列表还没挂载完时忽略，下一次操作会补上。
    } finally {
      // 位置回调可能在 scrollTo 返回后的下一帧才到，延后一帧再解除忽略。
      WidgetsBinding.instance.addPostFrameCallback((_) => _programmaticScroll = false);
    }
  }

  /// 卷轴模式手动滚动时，把"我在第几页"同步到导航条。
  void _onScrollPositions() {
    if (_programmaticScroll || !_scrollMode || !_userScrolling) return;
    final controller = _controller;
    if (controller == null) return;
    final positions = _itemPositions.itemPositions.value;
    if (positions.isEmpty) return;
    final top = positions.reduce((a, b) => a.itemLeadingEdge <= b.itemLeadingEdge ? a : b);
    final page = top.index + 1;
    if (page != controller.currentPage) {
      controller.goToPage(page);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _itemPositions.itemPositions.removeListener(_onScrollPositions);
    _controller?.removeListener(_onControllerChanged);
    _controller?.dispose();
    _pageController?.dispose();
    WakelockPlus.disable();
    BackgroundKeepAlive.stop();
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    super.dispose();
  }

  /// 翻页 / 卷轴两种浏览方式。
  void _toggleScrollMode() {
    setState(() {
      _scrollMode = !_scrollMode;
    });
    final controller = _controller;
    if (controller == null) return;
    final target = controller.currentPage;
    if (_scrollMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToPage(target));
    } else {
      // 从卷轴切回翻页：PageView 停在旧位置，要重新对齐。
      _jumpPageViewWhenReady(target);
    }
  }

  Future<void> _showQuizList() async {
    final controller = _controller;
    if (controller == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => QuizListSheet(controller: controller),
    );
  }

  Future<void> _showLocation() async {
    final controller = _controller;
    if (controller == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => LocationSheet(controller: controller),
    );
  }

  Future<void> _exportPresentation({required bool asPptx}) async {
    final controller = _controller;
    final presentation = controller?.presentation;
    if (controller == null || presentation == null) return;
    final http = controller.http;
    final progress = ValueNotifier<String>('准备中…');
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(asPptx ? '导出图片版 PPTX' : '导出图片 ZIP'),
        content: ValueListenableBuilder<String>(
          valueListenable: progress,
          builder: (context, value, _) => Text(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    String? savedPath;
    try {
      final path = asPptx
          ? await SlideExporter.exportPptx(
              presentation,
              (url) async {
                try {
                  return await http.bytes(url);
                } catch (_) {
                  return null;
                }
              },
              onProgress: (done, total) => progress.value = '$done / $total 页',
            )
          : await SlideExporter.exportZip(
              presentation,
              (url) async {
                try {
                  return await http.bytes(url);
                } catch (_) {
                  return null;
                }
              },
              onProgress: (done, total) => progress.value = '$done / $total 页',
            );
      savedPath = path;
      progress.value = '已保存到\n$path';
    } catch (e) {
      progress.value = '导出失败：$e';
    }
    await Future<void>.delayed(const Duration(milliseconds: 800));
    if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
    if (mounted && savedPath != null) showMessage(context, '导出完成：$savedPath');
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final theme = Theme.of(context);
    if (_initError != null) {
      return Scaffold(appBar: AppBar(title: const Text('课堂')), body: Center(child: Text(_initError!)));
    }
    if (controller == null) {
      return Scaffold(appBar: AppBar(title: Text(widget.credential.displayName)), body: const Center(child: CircularProgressIndicator()));
    }
    final presentation = controller.presentation;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(controller.title, style: theme.textTheme.titleMedium),
            Row(
              children: [
                Icon(
                  controller.connected ? Icons.wifi : Icons.wifi_off,
                  size: 12,
                  color: controller.connected ? Colors.green : theme.colorScheme.error,
                ),
                const SizedBox(width: 4),
                Text(
                  controller.lessonFinished ? '课堂已结束' : (controller.connected ? '已连接' : '连接中…'),
                  style: theme.textTheme.labelSmall,
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: _scrollMode ? '切换到翻页模式' : '切换到卷轴模式',
            onPressed: controller.presentation == null ? null : _toggleScrollMode,
            icon: Icon(_scrollMode ? Icons.view_carousel_outlined : Icons.view_agenda_outlined),
          ),
          IconButton(
            tooltip: '定位到老师当前页',
            onPressed: _locateTeacher,
            icon: const Icon(Icons.center_focus_strong),
          ),
          IconButton(
            tooltip: '全部题目',
            onPressed: _showQuizList,
            icon: Badge(
              isLabelVisible: controller.unlockedItems.isNotEmpty,
              label: Text('${controller.unlockedItems.length}'),
              child: const Icon(Icons.quiz_outlined),
            ),
          ),
          PopupMenuButton<String>(
            onSelected: (value) async {
              switch (value) {
                case 'reload':
                  await controller.reloadPresentation();
                  break;
                case 'pptx':
                  await _exportPresentation(asPptx: true);
                  break;
                case 'zip':
                  await _exportPresentation(asPptx: false);
                  break;
                case 'location':
                  await _showLocation();
                  break;
                case 'viewer':
                  _openFullscreen(controller);
                  break;
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(value: 'reload', child: Text('刷新课件')),
              const PopupMenuItem(value: 'pptx', child: Text('导出图片版 PPTX')),
              const PopupMenuItem(value: 'zip', child: Text('导出图片 ZIP')),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'viewer', child: Text('全屏查看当前页')),
              const PopupMenuItem(value: 'location', child: Text('位置签到')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (controller.needRecheckin)
            Container(
              width: double.infinity,
              color: theme.colorScheme.errorContainer,
              padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
              child: Row(
                children: [
                  Icon(Icons.link_off, size: 16, color: theme.colorScheme.onErrorContainer),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '课堂凭证已失效，需要重新签到',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.onErrorContainer),
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      final error = await controller.recheckin();
                      if (!mounted) return;
                      showMessage(context, error ?? '已重新签到');
                    },
                    child: const Text('重新签到'),
                  ),
                ],
              ),
            ),
          if (controller.missedItems.isNotEmpty)
            Container(
              width: double.infinity,
              color: theme.colorScheme.tertiaryContainer,
              padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
              child: Row(
                children: [
                  const Icon(Icons.history, size: 16),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '有 ${controller.missedItems.length} 道题在你离开期间开放过，可以补交',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  TextButton(onPressed: _showQuizList, child: const Text('查看')),
                  TextButton(
                    onPressed: () => controller.submitMissed(),
                    child: const Text('补交'),
                  ),
                ],
              ),
            ),
          if (controller.notice != null)
            Container(
              width: double.infinity,
              color: theme.colorScheme.secondaryContainer,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(controller.notice!, style: theme.textTheme.bodySmall),
            ),
          if (controller.autoSubmitTarget != null)
            Container(
              width: double.infinity,
              color: theme.colorScheme.tertiaryContainer,
              padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
              child: Row(
                children: [
                  const Icon(Icons.timer_outlined, size: 16),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '第 ${controller.autoSubmitTarget!.pageNumber} 页将在 '
                      '${controller.autoSubmitRemainingSeconds ?? 0} 秒后自动提交',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  TextButton(
                    onPressed: controller.cancelAutoSubmit,
                    child: const Text('取消'),
                  ),
                ],
              ),
            ),
          Expanded(
            child: presentation == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (controller.lessonFinished)
                            const Text('这堂课已经结束')
                          else if (controller.presentationError != null)
                            Text(
                              controller.presentationError!,
                              textAlign: TextAlign.center,
                            )
                          else
                            const Text('正在等待老师开始放映课件…', textAlign: TextAlign.center),
                          const SizedBox(height: 16),
                          if (!controller.lessonFinished) ...[
                            if (controller.presentationLoading)
                              const Padding(
                                padding: EdgeInsets.only(bottom: 12),
                                child: SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                ),
                              ),
                            FilledButton.icon(
                              onPressed: controller.presentationLoading
                                  ? null
                                  : controller.loadPresentationFromReport,
                              icon: const Icon(Icons.refresh),
                              label: const Text('加载课件'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                : GestureDetector(
                    onTap: () => _previewSlide(controller),
                    child: _scrollMode
                        ? _buildScrollView(controller, presentation)
                        : _buildPageView(controller, presentation),
                  ),
          ),
          if (presentation != null)
            SafeArea(
              top: false,
              child: Row(
                children: [
                  Expanded(
                    child: PageNavBar(
                      page: controller.currentPage,
                      total: presentation.slides.length,
                      onPrev: () => _jumpToPage(controller, controller.currentPage - 1),
                      onNext: () => _jumpToPage(controller, controller.currentPage + 1),
                      onJump: () async {
                        final target = await showPageJumpDialog(
                          context,
                          presentation.slides.length,
                          controller.currentPage,
                        );
                        if (target != null) _jumpToPage(controller, target);
                      },
                    ),
                  ),
                  // 跟随：开着时老师翻页自动跟过去，手动滑动会自动关闭。
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      selected: controller.following,
                      avatar: Icon(
                        controller.following ? Icons.gps_fixed : Icons.gps_not_fixed,
                        size: 16,
                      ),
                      label: const Text('跟随'),
                      onSelected: controller.setFollowing,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 翻页模式：一次一页，左右滑动。
  Widget _buildPageView(ClassroomController controller, Presentation presentation) {
    final theme = Theme.of(context);
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: PageView.builder(
      controller: _pageController,
      itemCount: presentation.slides.length,
      onPageChanged: (index) {
        if (_suppressPageChange || !_userScrolling) return;
        controller.goToPage(index + 1);
      },
      itemBuilder: (context, index) {
        final slide = presentation.slides[index];
        return Container(
          color: theme.colorScheme.surface,
          alignment: Alignment.center,
          child: RemoteImage(
            slide.bestImage,
            fit: BoxFit.contain,
            backgroundColor: theme.colorScheme.surface,
          ),
        );
      },
      ),
    );
  }

  /// 卷轴模式：所有页连续排列，可自由滚动；「老师在这一页」标注只看 teacherPage。
  Widget _buildScrollView(ClassroomController controller, Presentation presentation) {
    final theme = Theme.of(context);
    final ratio = presentation.width > 0 && presentation.height > 0
        ? presentation.width / presentation.height
        : 16 / 9;
    return Container(
      color: theme.colorScheme.surfaceContainerLow,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: ScrollablePositionedList.builder(
        itemScrollController: _itemScroll,
        itemPositionsListener: _itemPositions,
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: presentation.slides.length,
        itemBuilder: (context, index) {
          final slide = presentation.slides[index];
          final isTeacherPage = controller.teacherPageClamped == index + 1;
          return GestureDetector(
            onTap: () => _previewSlideAt(controller, index + 1),
            child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isTeacherPage
                    ? theme.colorScheme.primary
                    : theme.colorScheme.outlineVariant,
                width: isTeacherPage ? 2 : 1,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                AspectRatio(
                  aspectRatio: ratio,
                  child: ColoredBox(
                    color: theme.colorScheme.surface,
                    child: RemoteImage(
                      slide.bestImage,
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
                        '第 ${index + 1} / ${presentation.slides.length} 页',
                        style: theme.textTheme.labelSmall,
                      ),
                      const Spacer(),
                      if (isTeacherPage)
                        Text('老师正在这一页', style: theme.textTheme.labelSmall),
                    ],
                  ),
                ),
              ],
            ),
          ),
          );
        },
        ),
      ),
    );
  }

  /// 手动翻页 / 跳页：更新我的页码，并把视图移过去。
  void _jumpToPage(ClassroomController controller, int page) {
    final total = controller.presentation?.slides.length ?? 0;
    if (total == 0) return;
    controller.goToPage(page);
    final target = controller.currentPage.clamp(1, total);
    if (_scrollMode) {
      _scrollToPage(target);
      return;
    }
    final pageController = _pageController;
    if (pageController != null && pageController.hasClients) {
      pageController.jumpToPage(target - 1);
    }
  }

  /// 预览指定页（卷轴模式下点哪页看哪页）。
  void _previewSlideAt(ClassroomController controller, int page) {
    final presentation = controller.presentation;
    if (presentation == null || page < 1 || page > presentation.slides.length) return;
    _openViewer(controller, page);
  }

  void _previewSlide(ClassroomController controller) {
    if (controller.presentation == null) return;
    _openViewer(controller, controller.currentPage);
  }

  /// 打开全屏查看器（菜单里的「全屏查看当前页」也走这里）。
  Future<void> _openFullscreen(ClassroomController controller) async {
    _openViewer(controller, controller.currentPage);
  }

  void _openViewer(ClassroomController controller, int page) {
    final presentation = controller.presentation;
    if (presentation == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => SlideViewerPage(
          slides: presentation.slides,
          initialPage: page,
          title: presentation.title,
          controller: controller,
          http: controller.http,
        ),
      ),
    );
  }

}

/// 位置签到卡片：默认使用服务端坐标，可手动改或随机偏移。
class LocationSheet extends StatefulWidget {
  const LocationSheet({super.key, required this.controller});

  final ClassroomController controller;

  @override
  State<LocationSheet> createState() => _LocationSheetState();
}

class _LocationSheetState extends State<LocationSheet> {
  late final TextEditingController _lat;
  late final TextEditingController _lng;
  double _radius = 50;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final state = widget.controller.location;
    _lat = TextEditingController(text: state?.centerLat?.toStringAsFixed(6) ?? '');
    _lng = TextEditingController(text: state?.centerLng?.toStringAsFixed(6) ?? '');
    widget.controller.refreshLocation();
  }

  @override
  void dispose() {
    _lat.dispose();
    _lng.dispose();
    super.dispose();
  }

  void _resetToDefault() {
    final state = widget.controller.location;
    _lat.text = state?.centerLat?.toStringAsFixed(6) ?? '';
    _lng.text = state?.centerLng?.toStringAsFixed(6) ?? '';
    setState(() {});
  }

  void _randomize() {
    final state = widget.controller.location;
    final lat = state?.centerLat;
    final lng = state?.centerLng;
    if (lat == null || lng == null) {
      showMessage(context, '服务端还没有返回签到坐标');
      return;
    }
    final point = randomPointWithin(lat, lng, _radius);
    // 六位小数后再确认没有超出半径。
    final roundedLat = double.parse(point.lat.toStringAsFixed(6));
    final roundedLng = double.parse(point.lng.toStringAsFixed(6));
    if (distanceInMeters(lat, lng, roundedLat, roundedLng) > _radius) {
      _resetToDefault();
      return;
    }
    setState(() {
      _lat.text = roundedLat.toStringAsFixed(6);
      _lng.text = roundedLng.toStringAsFixed(6);
    });
  }

  Future<void> _submit() async {
    final error = validateCoordinateInput(_lat.text, _lng.text);
    if (error != null) {
      showMessage(context, error);
      return;
    }
    setState(() => _submitting = true);
    final message = await widget.controller.submitLocation(
      lat: double.parse(_lat.text.trim()),
      lng: double.parse(_lng.text.trim()),
    );
    if (!mounted) return;
    setState(() => _submitting = false);
    showMessage(context, message ?? '位置签到成功');
    if (message == null && Navigator.of(context).canPop()) {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final state = controller.location;
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('位置签到', style: theme.textTheme.titleMedium),
                const Spacer(),
                if (controller.locationBusy)
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
              ],
            ),
            if (state == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('正在查询签到状态…'),
              )
            else ...[
              Text(state.signed == true
                  ? '已签到${state.checkInTimeMs == null ? '' : '：${formatDateTime(DateTime.fromMillisecondsSinceEpoch(state.checkInTimeMs!))}'}'
                  : '尚未签到'),
              const SizedBox(height: 4),
              Text(
                state.hasVerifiableTarget
                    ? '服务端签到坐标：${state.centerLat!.toStringAsFixed(6)}, ${state.centerLng!.toStringAsFixed(6)}'
                    : '服务端没有返回可用的签到坐标，暂不能提交',
                style: theme.textTheme.bodySmall,
              ),
              if (state.address != null && state.address!.isNotEmpty)
                Text('地址：${state.address}', style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _lat,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                      decoration: const InputDecoration(labelText: '纬度', border: OutlineInputBorder()),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _lng,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                      decoration: const InputDecoration(labelText: '经度', border: OutlineInputBorder()),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.shuffle, size: 18),
                    label: Text('随机 ${_radius.round()} 米'),
                    onPressed: state.canSubmit ? _randomize : null,
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.restore, size: 18),
                    label: const Text('恢复默认'),
                    onPressed: _resetToDefault,
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.straighten, size: 18),
                    label: const Text('随机距离'),
                    onPressed: () async {
                      final controller = TextEditingController(text: _radius.round().toString());
                      final value = await showDialog<String>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: const Text('随机距离（米）'),
                          content: TextField(
                            controller: controller,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: const InputDecoration(border: OutlineInputBorder()),
                          ),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
                            FilledButton(
                              onPressed: () => Navigator.pop(context, controller.text),
                              child: const Text('确定'),
                            ),
                          ],
                        ),
                      );
                      final parsed = double.tryParse(value ?? '');
                      if (parsed == null || parsed < 1 || parsed > 10000) return;
                      setState(() => _radius = parsed);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: (!state.canSubmit || _submitting) ? null : _submit,
                  icon: const Icon(Icons.send),
                  label: Text(state.canSubmit ? '确认位置签到' : '当前不可签到'),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '提交后还要等服务端确认，只有状态变成已签到才算成功。坐标由你决定，程序不读取手机定位。',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
