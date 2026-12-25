import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/prefs.dart';

const _acceptedKey = 'disclaimer.accepted.v1';
const _minReadSeconds = 6;

/// 首次启动时弹出免责声明/免费声明；同意后不再弹出，内容保留在「关于」页。
Future<void> showFirstRunDisclaimerIfNeeded(BuildContext context) async {
  if (Prefs.getBool(_acceptedKey) == true) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const FirstRunDisclaimerDialog(),
  );
}

class FirstRunDisclaimerDialog extends StatefulWidget {
  const FirstRunDisclaimerDialog({super.key});

  @override
  State<FirstRunDisclaimerDialog> createState() => _FirstRunDisclaimerDialogState();
}

class _FirstRunDisclaimerDialogState extends State<FirstRunDisclaimerDialog> {
  final ScrollController _scroll = ScrollController();
  Timer? _timer;
  int _secondsLeft = _minReadSeconds;
  bool _reachedBottom = false;

  bool get _canAccept => _reachedBottom || _secondsLeft <= 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_reachedBottom || !_scroll.hasClients) return;
      if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 8) {
        setState(() => _reachedBottom = true);
      }
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return;
      setState(() {
        if (_secondsLeft > 0) _secondsLeft -= 1;
      });
      if (_secondsLeft <= 0) timer.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('欢迎使用雨课堂助手'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 340),
            child: SingleChildScrollView(
              controller: _scroll,
              child: Text(
                '欢迎使用雨课堂助手。这是一款非官方的第三方雨课堂辅助工具，与雨课堂、学堂在线及其关联方没有任何关系，未获其授权或认可。\n'
                '\n【完全免费】雨课堂助手永远免费开源。如果你是在任何地方“花钱买到”的，说明你被骗了，请立即退款。任何收费版本均为二次打包的诈骗版本，与本项目无关。本项目没有授权任何第三方售卖、代装、代充或收费提供使用。\n'
                '\n【使用风险】使用雨课堂平台接口属于非官方用法，账号存在被风控、限制或封禁的风险；软件按「现状」提供，不附带任何担保；使用产生的任何后果由使用者自行承担。\n'
                '\n【使用规范】仅供个人学习与技术交流，请勿用于商业用途、作弊、代考、批量代签或倒卖；请遵守所在学校及平台的规定。\n'
                '\n【开源协议】本项目以 GPL-3.0 授权：再分发时须保留声明、附完整对应源码并沿用同一许可证。\n'
                '\n【上游项目】FirmPluvia/ykt_assistant（Android 雨课堂客户端）、AneryCoft/course_helper（学习通 / 雨课堂课程管理工具），均为 GPL-3.0。\n'
                '\n完整声明与上游说明见「我的 → 关于」和项目仓库。',
                style: theme.textTheme.bodySmall,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _canAccept ? '可以点击“同意并继续”' : '请阅读到底部，或停留 $_secondsLeft 秒',
            style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.of(context).pop();
            SystemNavigator.pop();
          },
          child: const Text('不同意并退出'),
        ),
        FilledButton(
          onPressed: _canAccept
              ? () async {
                  await Prefs.setBool(_acceptedKey, true);
                  if (context.mounted) Navigator.of(context).pop();
                }
              : null,
          child: const Text('同意并继续'),
        ),
      ],
    );
  }
}
