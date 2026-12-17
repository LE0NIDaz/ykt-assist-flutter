import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/http.dart';
import '../export/slide_export.dart';
import '../models/presentation.dart';
import '../state/classroom.dart';
import 'widgets.dart';

/// 全屏课件查看器。
///
/// - 竖屏进入，可循环旋转到左横屏 / 右横屏（"反横屏"）
/// - 手势：点右侧下一页、左侧上一页；双指点按开关"跟随老师"
/// - 长按图片保存当前页
class SlideViewerPage extends StatefulWidget {
  const SlideViewerPage({
    super.key,
    required this.slides,
    required this.initialPage,
    required this.title,
    this.controller,
    this.http,
  });

  final List<Slide> slides;
  final int initialPage;
  final String title;

  /// 课堂内查看时传入，用于"跟随老师"（历史课件传 null）。
  final ClassroomController? controller;

  /// 用于保存图片；为空时长按保存会提示不可用。
  final RainHttp? http;

  @override
  State<SlideViewerPage> createState() => _SlideViewerPageState();
}

enum _Rotation { portrait, landscapeLeft, landscapeRight }

class _SlideViewerPageState extends State<SlideViewerPage> {
  late int _page = widget.initialPage;
  _Rotation _rotation = _Rotation.portrait;
  bool _saving = false;

  ClassroomController? get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller?.addListener(_onControllerChanged);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void dispose() {
    _controller?.removeListener(_onControllerChanged);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final controller = _controller;
    if (controller != null && controller.following) {
      final teacher = controller.teacherPageClamped;
      if (teacher != _page) setState(() => _page = teacher);
      return;
    }
    setState(() {});
  }

  void _go(int page) {
    final total = widget.slides.length;
    if (total == 0) return;
    setState(() => _page = page.clamp(1, total));
    _controller?.goToPage(_page);
  }

  Future<void> _rotate() async {
    final next = switch (_rotation) {
      _Rotation.portrait => _Rotation.landscapeLeft,
      _Rotation.landscapeLeft => _Rotation.landscapeRight,
      _Rotation.landscapeRight => _Rotation.portrait,
    };
    setState(() => _rotation = next);
    switch (next) {
      case _Rotation.portrait:
        await SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
        break;
      case _Rotation.landscapeLeft:
        await SystemChrome.setPreferredOrientations(const [DeviceOrientation.landscapeLeft]);
        break;
      case _Rotation.landscapeRight:
        await SystemChrome.setPreferredOrientations(const [DeviceOrientation.landscapeRight]);
        break;
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  void _toggleFollow() {
    final controller = _controller;
    if (controller == null) {
      showMessage(context, '历史课件没有老师页，无法跟随');
      return;
    }
    final next = !controller.following;
    controller.setFollowing(next);
    if (next) _page = controller.teacherPageClamped;
    setState(() {});
    showMessage(context, next ? '已开启跟随老师' : '已停止跟随');
  }

  /// 长按保存当前页单图。
  Future<void> _saveCurrent() async {
    if (_saving) return;
    final http = widget.http;
    final slide = _currentSlide;
    final url = slide?.bestImage;
    if (http == null || url == null) {
      showMessage(context, '这一页没有可保存的图片');
      return;
    }
    setState(() => _saving = true);
    try {
      final bytes = await http.bytes(url);
      final path = await SlideExporter.saveSlideImage(bytes, widget.title, _page);
      if (mounted) showMessage(context, '已保存到 $path');
    } catch (e) {
      if (mounted) showMessage(context, '保存失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Slide? get _currentSlide {
    final slides = widget.slides;
    if (slides.isEmpty) return null;
    return slides[(_page - 1).clamp(0, slides.length - 1)];
  }

  @override
  Widget build(BuildContext context) {
    final slides = widget.slides;
    final url = _currentSlide?.bestImage;
    final controller = _controller;

    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) {
          final width = MediaQuery.sizeOf(context).width;
          if (details.localPosition.dx > width * 0.5) {
            _go(_page + 1);
          } else {
            _go(_page - 1);
          }
        },
        onLongPress: _saveCurrent,
        onScaleStart: (details) {
          if (details.pointerCount >= 2) _toggleFollow();
        },
        child: Stack(
          children: [
            Positioned.fill(
              child: url == null
                  ? const Center(child: Text('没有可显示的页面', style: TextStyle(color: Colors.white70)))
                  : InteractiveViewer(
                      minScale: 1,
                      maxScale: 5,
                      child: Center(
                        child: Image.network(
                          url,
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) => const Center(
                            child: Text('图片加载失败', style: TextStyle(color: Colors.white70)),
                          ),
                        ),
                      ),
                    ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        widget.title,
                        style: const TextStyle(color: Colors.white38, fontSize: 12),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: SafeArea(
                bottom: false,
                child: Row(
                  children: [
                    IconButton(
                      tooltip: '关闭',
                      color: Colors.white,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                    const Spacer(),
                    if (_saving)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white70),
                        ),
                      )
                    else
                      IconButton(
                        tooltip: '保存这一页（也可长按图片）',
                        color: Colors.white,
                        onPressed: _saveCurrent,
                        icon: const Icon(Icons.download),
                      ),
                    IconButton(
                      tooltip: '旋转屏幕（竖屏 → 左横屏 → 右横屏）',
                      color: Colors.white,
                      onPressed: _rotate,
                      icon: const Icon(Icons.screen_rotation),
                    ),
                    IconButton(
                      tooltip: controller == null
                          ? '历史课件无跟随'
                          : (controller.following ? '停止跟随' : '跟随老师'),
                      color: controller?.following == true ? Colors.lightGreenAccent : Colors.white,
                      onPressed: _toggleFollow,
                      icon: Icon(
                        controller?.following == true ? Icons.gps_fixed : Icons.gps_not_fixed,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      const SizedBox(width: 12),
                      Text(
                        '$_page / ${slides.length}',
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                      const Spacer(),
                      if (controller != null && controller.awayFromTeacher && !controller.following)
                        TextButton(
                          onPressed: () {
                            setState(() => _page = controller.teacherPageClamped);
                            controller.jumpToTeacher();
                          },
                          child: const Text('回到老师页'),
                        ),
                      const SizedBox(width: 12),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
