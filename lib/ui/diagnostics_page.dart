import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/log.dart';
import 'widgets.dart';

/// 诊断页：列出失败的接口和服务器原话，方便截图或复制后发出来定位。
class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key});

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  @override
  void initState() {
    super.initState();
    Log.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final failures = Log.failures;
    return Scaffold(
      appBar: AppBar(
        title: const Text('接口诊断'),
        actions: [
          IconButton(
            tooltip: '复制全部',
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: Log.dumpFailures()));
              if (mounted) showMessage(context, '已复制 ${failures.length} 条失败记录');
            },
            icon: const Icon(Icons.copy_all),
          ),
          IconButton(
            tooltip: '清空',
            onPressed: Log.clearFailures,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
      body: failures.isEmpty
          ? const Center(child: Text('还没有失败的请求'))
          : ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: failures.length,
              separatorBuilder: (_, _) => const Divider(),
              itemBuilder: (context, index) {
                final item = failures[index];
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Chip(
                          label: Text('${item.status ?? '-'}'),
                          visualDensity: VisualDensity.compact,
                          backgroundColor: theme.colorScheme.errorContainer,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '${item.method} ${item.path}',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                        Text(item.timeText, style: theme.textTheme.bodySmall),
                      ],
                    ),
                    if (item.code != null) Text('业务码：${item.code}', style: theme.textTheme.bodySmall),
                    const SizedBox(height: 4),
                    SelectableText(
                      item.body.isEmpty ? '（空响应）' : item.body,
                      style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                    ),
                  ],
                );
              },
            ),
    );
  }
}
