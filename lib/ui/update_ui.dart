import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/media_store.dart';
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
                  '镜像下载一般国内更快、不用代理；GitHub 直连可能需要代理。',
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
          TextButton(
            onPressed: () => _openReleasePage(info),
            child: const Text('GitHub 页面'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              _downloadWithChoice(context, info);
            },
            child: const Text('直接下载'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              final mirror = await _pickMirror(context);
              if (mirror == null) return;
              if (!context.mounted) return;
              await _downloadWithChoice(context, info, mirror: mirror);
            },
            child: const Text('镜像下载'),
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

Future<UpdateMirror?> _pickMirror(BuildContext context) {
  return showModalBottomSheet<UpdateMirror>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ListTile(
            title: Text('选择镜像源'),
            subtitle: Text('镜像一般国内更快，不需要代理'),
          ),
          for (final mirror in updateMirrors)
            ListTile(
              leading: const Icon(Icons.cloud_download_outlined),
              title: Text(mirror.name),
              subtitle: Text(mirror.description),
              onTap: () => Navigator.of(sheetContext).pop(mirror),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

Future<void> _downloadWithChoice(
  BuildContext context,
  UpdateInfo info, {
  UpdateMirror? mirror,
}) async {
  final progress = ValueNotifier<double>(0);
  BuildContext? progressContext;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      progressContext = dialogContext;
      return PopScope(
        canPop: false,
        child: AlertDialog(
          content: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (_, value, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('正在下载安装包…'),
                const SizedBox(height: 16),
                LinearProgressIndicator(value: value > 0 ? value : null),
                const SizedBox(height: 8),
                Text('${(value * 100).round()}%'),
              ],
            ),
          ),
        ),
      );
    },
  );
  try {
    final saved = await UpdateService.instance.download(
      info,
      mirror: mirror,
      onProgress: (value) => progress.value = value,
    );
    if (progressContext != null && progressContext!.mounted) {
      Navigator.of(progressContext!).pop();
    }
    if (context.mounted) {
      await _showDownloadResult(context, saved);
    }
  } catch (e) {
    if (progressContext != null && progressContext!.mounted) {
      Navigator.of(progressContext!).pop();
    }
    if (context.mounted) await _showDownloadFailed(context, info, mirror, e);
  }
}

/// 下载失败：给出错误、用于排查的 URL，以及「复制链接 / 浏览器打开」两条兜底路径。
Future<void> _showDownloadFailed(
  BuildContext context,
  UpdateInfo info,
  UpdateMirror? mirror,
  Object error,
) {
  final name = UpdateService.instance.assetNameForPlatform();
  final direct = info.assetUrl(name);
  final url = mirror == null ? direct : '${mirror.prefix}$direct';
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      return AlertDialog(
        title: const Text('下载失败'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText('$error', style: theme.textTheme.bodySmall),
              const SizedBox(height: 10),
              Text(
                '如果出现 HandshakeException / 连接被中断，是当前网络访问不了 GitHub 或镜像。'
                '可以开启代理（全局模式）后重试，或复制链接到浏览器里下载。',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              SelectableText(url, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: url));
              showMessage(dialogContext, '已复制下载链接');
            },
            child: const Text('复制链接'),
          ),
          TextButton(
            onPressed: () async {
              final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
              if (!ok && dialogContext.mounted) showMessage(dialogContext, '无法打开浏览器');
            },
            child: const Text('浏览器打开'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}

Future<void> _showDownloadResult(BuildContext context, UpdateDownloadResult saved) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      return AlertDialog(
        title: const Text('下载完成'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('已将安装包保存到：'),
              const SizedBox(height: 6),
              SelectableText(
                saved.displayPath,
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (saved.isIpa) ...[
                const SizedBox(height: 10),
                Text(
                  '这是未签名的 IPA，需要用自签工具安装。',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
          if (saved.canInstall)
            FilledButton(
              onPressed: () async {
                final ok = await MediaStore.installApk(saved.contentUri!);
                if (!dialogContext.mounted) return;
                if (ok) {
                  Navigator.of(dialogContext).pop();
                } else {
                  showMessage(
                    dialogContext,
                    '如提示未授权，请在系统设置里允许本应用安装未知应用后再试',
                  );
                }
              },
              child: const Text('安装'),
            ),
        ],
      );
    },
  );
}
