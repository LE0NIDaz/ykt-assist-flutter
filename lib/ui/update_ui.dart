import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state/update_service.dart';
import 'widgets.dart';

/// 课程首页顶部的更新横幅：不打断操作；点叉后记下版本，之后不再显示（直到新版）。
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<UpdateInfo?>(
      valueListenable: UpdateService.instance.available,
      builder: (context, info, _) {
        if (info == null) return const SizedBox.shrink();
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          decoration: BoxDecoration(
            color: theme.colorScheme.secondaryContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => showUpdateDialog(context, info),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
                    child: Row(
                      children: [
                        Icon(
                          Icons.system_update_alt,
                          size: 20,
                          color: theme.colorScheme.onSecondaryContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '发现新版本 v${info.version} · 查看',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSecondaryContainer,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: '忽略此版本',
                icon: Icon(Icons.close, size: 20, color: theme.colorScheme.onSecondaryContainer),
                onPressed: () => UpdateService.instance.dismiss(info.version),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 发现新版本弹窗：更新说明 + 必要性 + 三个下载入口。
Future<void> showUpdateDialog(BuildContext context, UpdateInfo info) {
  final requiredUpdate = info.necessity == UpdateNecessity.required;
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      return AlertDialog(
        title: const Text('发现新版本'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'v${info.version}',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: requiredUpdate
                            ? theme.colorScheme.errorContainer
                            : theme.colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        requiredUpdate ? '必须更新' : '可选更新',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: requiredUpdate
                              ? theme.colorScheme.onErrorContainer
                              : theme.colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(info.notes.isEmpty ? '暂无更新说明' : info.notes),
                const SizedBox(height: 16),
                Text(
                  '点击下方按钮会打开 GitHub Release 页面，请在浏览器里下载对应的安装包。',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await UpdateService.instance.dismiss(info.version);
              if (dialogContext.mounted) Navigator.of(dialogContext).pop();
            },
            child: const Text('跳过此版本'),
          ),
          FilledButton(
            onPressed: () => _openReleasePage(info),
            child: const Text('前往 GitHub 下载'),
          ),
        ],
      );
    },
  );
}

Future<void> checkUpdatesManually(BuildContext context) async {
  BuildContext? loadingContext;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      loadingContext = dialogContext;
      return const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
              SizedBox(width: 16),
              Expanded(child: Text('正在检查更新…')),
            ],
          ),
        ),
      );
    },
  );
  try {
    final info = await UpdateService.instance.manualCheck();
    if (loadingContext != null && loadingContext!.mounted) {
      Navigator.of(loadingContext!).pop();
    }
    if (!context.mounted) return;
    if (info == null) {
      showMessage(context, '已是最新版本');
    } else {
      await showUpdateDialog(context, info);
    }
  } catch (e) {
    if (loadingContext != null && loadingContext!.mounted) {
      Navigator.of(loadingContext!).pop();
    }
    if (context.mounted) showMessage(context, '检查更新失败：$e');
  }
}

Future<void> _openReleasePage(UpdateInfo info) async {
  final uri = Uri.tryParse(info.releasePageUrl);
  if (uri == null) return;
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}
