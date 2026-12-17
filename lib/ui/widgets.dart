import 'package:flutter/material.dart';

/// 极简 HTML 渲染：雨课堂题干与选项里会出现 <p>/<br>/<b> 之类的标签。
TextSpan htmlToTextSpan(
  String html, {
  TextStyle? style,
  Color? linkColor,
  int maxLines = 200,
}) {
  final spans = <TextSpan>[];
  final buffer = StringBuffer();

  void flush() {
    if (buffer.isEmpty) return;
    spans.add(TextSpan(text: buffer.toString(), style: style));
    buffer.clear();
  }

  var bold = false;
  var italic = false;
  var i = 0;
  while (i < html.length) {
    final ch = html[i];
    if (ch == '<') {
      final end = html.indexOf('>', i);
      if (end < 0) {
        buffer.write(html.substring(i));
        break;
      }
      final tag = html.substring(i + 1, end).trim().toLowerCase();
      if (tag.startsWith('br') || tag == '/p' || tag == '/div' || tag == '/li') {
        buffer.write('\n');
      } else if (tag == 'b' || tag == 'strong') {
        flush();
        bold = true;
      } else if (tag == '/b' || tag == '/strong') {
        flush();
        bold = false;
      } else if (tag == 'i' || tag == 'em') {
        flush();
        italic = true;
      } else if (tag == '/i' || tag == '/em') {
        flush();
        italic = false;
      } else if (tag == 'li') {
        buffer.write('· ');
      }
      i = end + 1;
      continue;
    }
    if (ch == '&') {
      final end = html.indexOf(';', i);
      if (end > i && end - i <= 8) {
        final entity = html.substring(i + 1, end);
        const table = {
          'nbsp': ' ',
          'lt': '<',
          'gt': '>',
          'amp': '&',
          'quot': '"',
          'apos': "'",
        };
        if (table.containsKey(entity)) {
          buffer.write(table[entity]);
          i = end + 1;
          continue;
        }
      }
    }
    buffer.write(ch);
    i++;
  }
  flush();
  return TextSpan(
    children: spans,
    style: style?.copyWith(fontWeight: bold ? FontWeight.w600 : null, fontStyle: italic ? FontStyle.italic : null),
  );
}

/// 简单的秒数格式化。
String formatCountdown(Duration duration) {
  final total = duration.inSeconds;
  final minutes = total ~/ 60;
  final seconds = total % 60;
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}

String formatDateTime(DateTime? time) {
  if (time == null) return '';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
}

/// 统一的小标题样式。
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Row(
        children: [
          Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          const Spacer(),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// 网络图片，统一错误占位。
///
/// `gaplessPlayback` 很关键：翻页 / 每秒重建时保留上一帧，避免先白一下再出图。
class RemoteImage extends StatelessWidget {
  const RemoteImage(
    this.url, {
    super.key,
    this.fit = BoxFit.contain,
    this.width,
    this.height,
    this.cacheWidth,
    this.backgroundColor,
  });

  final String? url;
  final BoxFit fit;
  final double? width;
  final double? height;

  /// 按显示宽度解码，减少大图反复解码造成的掉帧。
  final int? cacheWidth;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final source = url;
    if (source == null || source.isEmpty) {
      return Container(
        width: width,
        height: height,
        color: backgroundColor ?? Theme.of(context).colorScheme.surfaceContainerHighest,
        alignment: Alignment.center,
        child: const Icon(Icons.image_not_supported_outlined),
      );
    }
    return Image.network(
      source,
      fit: fit,
      width: width,
      height: height,
      cacheWidth: cacheWidth,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || frame != null) return child;
        return Container(
          width: width,
          height: height,
          color: backgroundColor ?? Theme.of(context).colorScheme.surfaceContainerHighest,
          alignment: Alignment.center,
          child: const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
        );
      },
      errorBuilder: (context, error, stack) => Container(
        width: width,
        height: height,
        color: backgroundColor ?? Theme.of(context).colorScheme.surfaceContainerHighest,
        alignment: Alignment.center,
        child: const Icon(Icons.broken_image_outlined),
      ),
    );
  }
}

void showMessage(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

/// 让用户输入要跳转的页码，返回 null 表示取消。
Future<int?> showPageJumpDialog(BuildContext context, int total, int current) async {
  final controller = TextEditingController(text: '$current');
  final result = await showDialog<int>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('跳到指定页（共 $total 页）'),
      content: TextField(
        controller: controller,
        keyboardType: TextInputType.number,
        autofocus: true,
        decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '页码'),
        onSubmitted: (value) => Navigator.pop(context, int.tryParse(value.trim())),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () => Navigator.pop(context, int.tryParse(controller.text.trim())),
          child: const Text('跳转'),
        ),
      ],
    ),
  );
  if (result == null) return null;
  if (result < 1) return 1;
  if (result > total) return total;
  return result;
}

/// 课件翻页条：上一页 / 页码（可点开跳转） / 下一页。
class PageNavBar extends StatelessWidget {
  const PageNavBar({
    super.key,
    required this.page,
    required this.total,
    required this.onPrev,
    required this.onNext,
    required this.onJump,
    this.foregroundColor,
  });

  final int page;
  final int total;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final VoidCallback onJump;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final color = foregroundColor ?? Theme.of(context).colorScheme.onSurface;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: '上一页',
          onPressed: page <= 1 ? null : onPrev,
          icon: const Icon(Icons.chevron_left),
          color: color,
        ),
        InkWell(
          onTap: onJump,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('$page / $total', style: TextStyle(color: color, fontSize: 14)),
                const SizedBox(width: 4),
                Icon(Icons.unfold_more, size: 14, color: color),
              ],
            ),
          ),
        ),
        IconButton(
          tooltip: '下一页',
          onPressed: page >= total ? null : onNext,
          icon: const Icon(Icons.chevron_right),
          color: color,
        ),
      ],
    );
  }
}
