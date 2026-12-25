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
      title: const Text('使用须知'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 340),
            child: SingleChildScrollView(
              controller: _scroll,
              child: Text(
                '欢迎使用雨课堂助手。使用前请留意：\n'
                '\n【获取渠道】本项目免费开源，安装包只在 GitHub 仓库 LE0NIDaz/ykt-assist-flutter 的 Releases 页面发布。如果你是在其他渠道付费取得的，建议先核对一下来源。\n'
                '\n【非官方工具】本程序是非官方的第三方雨课堂辅助工具，与雨课堂、学堂在线及其关联方没有任何关系，未获其授权或认可。\n'
                '\n【使用风险】本程序通过非官方接口工作，平台规则可能不认可第三方客户端或自动化行为。使用本程序可能导致账号被风控、限制或封禁；相关后果由使用者自行承担。\n'
                '\n【按现状提供】软件按「现状」提供，不附带任何明示或默示的担保；接口可能随时调整，部分功能可能失效。\n'
                '\n【使用规范】仅供个人学习与技术交流，请勿用于商业用途、作弊、代考、批量代签等用途；请遵守所在学校及平台的规定。\n'
                '\n【开源许可】本项目以 GPL-3.0 开源，派生自 FirmPluvia/ykt_assistant 与 AneryCoft/course_helper（GPL-3.0）。\n'
                '\n完整说明见「我的 → 关于」和项目仓库。',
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
