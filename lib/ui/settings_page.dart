import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/android_keep_alive.dart';
import '../core/classroom_prefs.dart';
import '../core/errors.dart';
import '../core/http.dart';
import '../core/log.dart';
import '../core/storage_prefs.dart';
import '../api/cloud_api.dart';
import '../models/user.dart';
import '../state/accounts.dart';
import '../state/ai.dart';
import '../state/sync.dart';
import '../state/cloud_config.dart';
import 'cloud_page.dart';
import 'diagnostics_page.dart';
import 'self_check_page.dart';
import 'update_ui.dart';
import 'widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late SyncSettings _sync = SyncSettings();
  RainUser? _user;

  @override
  void initState() {
    super.initState();
    _user = AccountStore.instance.current;
    if (_user != null) _sync = SyncSettings.load(_user!);
  }

  Future<void> _saveSync() async {
    final user = _user;
    if (user == null) return;
    await _sync.save(user);
    if (mounted) showMessage(context, '同步设置已保存');
  }

  Future<void> _editUserAgent() async {
    final controller = TextEditingController(text: RainHeaders.userAgent);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('User-Agent'),
        content: TextField(
          controller: controller,
          minLines: 3,
          maxLines: 6,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('恢复设备默认'),
          ),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result == null) return;
    if (result.isEmpty) {
      await RainHeaders.setUserAgent(null);
    } else {
      final error = RainHeaders.validate(result);
      if (error != null) {
        if (mounted) showMessage(context, error);
        return;
      }
      await RainHeaders.setUserAgent(result);
    }
    if (mounted) setState(() {});
  }

  Future<void> _showCookie() async {
    final user = _user;
    if (user == null) {
      showMessage(context, '请先登录');
      return;
    }
    final http = await RainHttp.forUser(user.server, user.uid);
    final cookie = http.cookies.flatten();
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('当前账号 Cookie'),
        content: SingleChildScrollView(child: SelectableText(cookie.isEmpty ? '（空）' : cookie)),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: cookie));
              if (context.mounted) Navigator.pop(context);
              if (mounted) showMessage(this.context, '已复制');
            },
            child: const Text('复制'),
          ),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = _user;
    final others = user == null ? <RainUser>[] : AccountStore.instance.othersOn(user.server);
    return Scaffold(
      appBar: AppBar(title: const Text('请求与同步设置')),
      body: ListView(
        children: [
          const SectionTitle('请求'),
          ListTile(
            leading: const Icon(Icons.fingerprint),
            title: const Text('User-Agent'),
            subtitle: Text(
              RainHeaders.userAgent.length > 90
                  ? '${RainHeaders.userAgent.substring(0, 90)}…'
                  : RainHeaders.userAgent,
            ),
            onTap: _editUserAgent,
          ),
          ListTile(
            leading: const Icon(Icons.cookie_outlined),
            title: const Text('管理 Cookie'),
            subtitle: Text(user == null ? '请先登录' : '查看并复制 ${user.server.host} 的 Cookie'),
            onTap: user == null ? null : _showCookie,
          ),
          const Divider(),
          const SectionTitle('同步'),
          if (user == null)
            const ListTile(title: Text('登录后可设置多账号同步'))
          else ...[
            SwitchListTile(
              value: _sync.syncCheckin,
              onChanged: (value) {
                setState(() => _sync.syncCheckin = value);
                _saveSync();
              },
              title: const Text('同步签到入课'),
              subtitle: const Text('当前账号签到成功后，依次为所选账号入课'),
            ),
            SwitchListTile(
              value: _sync.syncAnswer,
              onChanged: (value) {
                setState(() => _sync.syncAnswer = value);
                _saveSync();
              },
              title: const Text('同步提交答案'),
              subtitle: const Text('每个账号使用自己的会话与课堂凭证；主观题会各生成一份不同措辞的答案'),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Text('扫码签到的处理方式'),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      '扫到动态二维码后立即按这里的方式执行，不再弹窗（码只有约 8 秒）。',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  RadioListTile<String>(
                    dense: true,
                    title: const Text('仅当前账号'),
                    value: 'local',
                    groupValue: _sync.qrMode,
                    onChanged: (value) {
                      setState(() => _sync.qrMode = value ?? 'local');
                      _saveSync();
                    },
                  ),
                  RadioListTile<String>(
                    dense: true,
                    title: const Text('本机全部账号（并发）'),
                    subtitle: const Text('各账号用自己的登录态，同时换票签到'),
                    value: 'local-all',
                    groupValue: _sync.qrMode,
                    onChanged: (value) {
                      setState(() => _sync.qrMode = value ?? 'local');
                      _saveSync();
                    },
                  ),
                  RadioListTile<String>(
                    dense: true,
                    title: const Text('上传到云端'),
                    subtitle: const Text('由服务器上的所有账号换票签到'),
                    value: 'cloud',
                    groupValue: _sync.qrMode,
                    onChanged: (value) {
                      setState(() => _sync.qrMode = value ?? 'local');
                      _saveSync();
                    },
                  ),
                ],
              ),
            ),
            SwitchListTile(
              value: _sync.independentSubjective,
              onChanged: (value) {
                setState(() => _sync.independentSubjective = value);
                _saveSync();
              },
              title: const Text('主观题各生成不同答案'),
              subtitle: const Text('同步时用 AI 给每个账号改写一份，避免几份答案完全一样（需要配置 AI）'),
            ),
            SwitchListTile(
              value: _sync.autoEnter,
              onChanged: (value) {
                setState(() => _sync.autoEnter = value);
                _saveSync();
              },
              title: const Text('定时刷新并自动入课'),
              subtitle: Text(
                '每 ${_sync.autoEnterSeconds} 秒检查一次，发现开课自动进班（仅 App 在前台时生效）',
              ),
            ),
            if (_sync.autoEnter)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    const Text('间隔'),
                    Expanded(
                      child: Slider(
                        value: _sync.autoEnterSeconds.toDouble().clamp(15, 300),
                        min: 15,
                        max: 300,
                        divisions: 19,
                        label: '${_sync.autoEnterSeconds}s',
                        onChanged: (value) =>
                            setState(() => _sync.autoEnterSeconds = (value / 15).round() * 15),
                        onChangeEnd: (_) => _saveSync(),
                      ),
                    ),
                    Text('${_sync.autoEnterSeconds}s'),
                  ],
                ),
              ),
            SwitchListTile(
              value: _sync.syncLocation,
              onChanged: (value) {
                setState(() => _sync.syncLocation = value);
                _saveSync();
              },
              title: const Text('同步位置签到'),
              subtitle: const Text('使用本卡片选定的坐标逐个提交'),
            ),
            SwitchListTile(
              value: _sync.resultCard,
              onChanged: (value) {
                setState(() => _sync.resultCard = value);
                _saveSync();
              },
              title: const Text('同步结果用卡片提示'),
              subtitle: const Text('关闭时只在结束时用一条提示汇总'),
            ),
            ListTile(
              leading: const Icon(Icons.group_outlined),
              title: const Text('同步范围'),
              subtitle: Text(
                _sync.allOthers
                    ? '同服务器全部其他账号（含以后新增）'
                    : '已选择 ${_sync.selected.length} 个账号',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: others.isEmpty
                  ? null
                  : () async {
                      final selected = await showDialog<Set<String>>(
                        context: context,
                        builder: (context) => _ScopeDialog(
                          others: others,
                          initial: _sync.allOthers ? others.map((e) => e.storageId).toSet() : _sync.selected,
                          allOthers: _sync.allOthers,
                        ),
                      );
                      if (selected == null) return;
                      setState(() {
                        _sync.allOthers = false;
                        _sync.selected
                          ..clear()
                          ..addAll(selected);
                      });
                      _saveSync();
                    },
            ),
            if (others.isEmpty)
              const ListTile(
                subtitle: Text('同一服务器下没有其他账号，添加账号后才能同步'),
              ),
          ],
          const Divider(),
          const SectionTitle('课堂'),
          SwitchListTile(
            value: ClassroomPrefs.keepScreenOn,
            onChanged: (value) async {
              await ClassroomPrefs.setKeepScreenOn(value);
              if (mounted) setState(() {});
            },
            title: const Text('课堂页保持屏幕常亮'),
            subtitle: const Text('上课时不自动锁屏，WebSocket 不会因为锁屏断开'),
          ),
          SwitchListTile(
            value: ClassroomPrefs.keepAliveSupported && ClassroomPrefs.backgroundKeepAlive,
            onChanged: ClassroomPrefs.keepAliveSupported
                ? (value) async {
                    await ClassroomPrefs.setBackgroundKeepAlive(value);
                    // 立刻生效：开启就起服务（会看到常驻通知），关闭就停。
                    if (value) {
                      await BackgroundKeepAlive.start();
                    } else {
                      await BackgroundKeepAlive.stop();
                    }
                    if (!mounted) return;
                    setState(() {});
                    final running = Platform.isAndroid
                        ? await AndroidKeepAlive.isRunning()
                        : BackgroundKeepAlive.active;
                    final denied = Platform.isAndroid &&
                        !await AndroidKeepAlive.hasNotificationPermission();
                    if (!mounted) return;
                    if (!value) {
                      showMessage(context, '已关闭后台保活');
                    } else if (!running) {
                      showMessage(context, '开启失败：系统拒绝了前台服务，请允许「后台运行/自启动」');
                    } else if (denied) {
                      showMessage(context, '服务已启动，但通知权限未授予，常驻通知会被系统隐藏');
                    } else {
                      showMessage(context, '已开启：通知栏应出现「雨课堂助手正在保活」');
                    }
                  }
                : null,
            title: const Text('后台保活（实验）'),
            subtitle: Text(
              Platform.isAndroid
                  ? '用前台服务（常驻通知）让 App 切后台后继续收题；'
                      '耗电会增加，部分国产系统仍需允许「后台运行/自启动」。'
                  : '切到后台后用静音音频维持进程，勉强继续收题；'
                      '耗电明显，长时间后台仍可能被系统杀掉，且只在自签安装时可用。',
            ),
          ),
          SwitchListTile(
            value: ClassroomPrefs.autoRetryMissed,
            onChanged: (value) async {
              await ClassroomPrefs.setAutoRetryMissed(value);
              if (mounted) setState(() {});
            },
            title: const Text('回课堂时自动补交漏掉的题'),
            subtitle: const Text(
              '重连后对比课堂时间线，把离开期间开放过、还没交的题用缓存的 AI 答案补交。'
              '补交是否被接受由老师/服务端决定，需要先打开「自动提交」。',
            ),
          ),
          const Divider(),
          const SectionTitle('其他'),
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: const Text('导出目录'),
            subtitle: Text(
              StoragePrefs.customDir ??
                  (Platform.isAndroid
                      ? '默认：图片进相册（Pictures/雨课堂助手），其它进 Download/雨课堂助手'
                      : '默认：文件 App → 雨课堂助手 → exports'),
            ),
            trailing: StoragePrefs.customDir == null
                ? null
                : TextButton(
                    onPressed: () async {
                      await StoragePrefs.setCustomDir(null);
                      if (mounted) setState(() {});
                    },
                    child: const Text('恢复默认'),
                  ),
            onTap: _pickExportDir,
          ),
          ListTile(
            leading: const Icon(Icons.cloud_outlined),
            title: const Text('云端签到'),
            subtitle: const Text('服务器地址 + 口令；手机不打开也能自动签到'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CloudPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.smart_toy_outlined),
            title: const Text('AI 答题配置'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AiSettingsPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.receipt_long_outlined),
            title: const Text('运行日志'),
            subtitle: const Text('仅保存在内存，重启后清空'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const LogPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.health_and_safety_outlined),
            title: const Text('自检'),
            subtitle: const Text('一条条检查登录、课程、动态、凭证、课件接口'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SelfCheckPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.system_update_alt),
            title: const Text('检查更新'),
            subtitle: const Text('从 GitHub 检查是否有新版本'),
            onTap: () => checkUpdatesManually(context),
          ),
          ListTile(
            leading: const Icon(Icons.bug_report_outlined),
            title: const Text('接口诊断'),
            subtitle: const Text('查看失败接口与服务器原话，可一键复制'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const DiagnosticsPage()),
            ),
          ),
        ],
      ),
    );
  }
  Future<void> _pickExportDir() async {
    final path = await StoragePrefs.pickDirectory();
    if (path == null || path.isEmpty) return;
    await StoragePrefs.setCustomDir(path);
    if (!mounted) return;
    setState(() {});
    showMessage(context, '导出目录已改为 $path');
  }
}




class _ScopeDialog extends StatefulWidget {
  const _ScopeDialog({required this.others, required this.initial, required this.allOthers});

  final List<RainUser> others;
  final Set<String> initial;
  final bool allOthers;

  @override
  State<_ScopeDialog> createState() => _ScopeDialogState();
}

class _ScopeDialogState extends State<_ScopeDialog> {
  late final Set<String> _selected = {...widget.initial};

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('同步账号范围'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: widget.others
              .map(
                (user) => CheckboxListTile(
                  value: _selected.contains(user.storageId),
                  onChanged: (value) {
                    setState(() {
                      if (value == true) {
                        _selected.add(user.storageId);
                      } else {
                        _selected.remove(user.storageId);
                      }
                    });
                  },
                  title: Text(user.name),
                  subtitle: Text(user.server.label),
                ),
              )
              .toList(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() {
            for (final user in widget.others) {
              _selected.add(user.storageId);
            }
          }),
          child: const Text('全选'),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, _selected), child: const Text('确定')),
      ],
    );
  }
}

class AiSettingsPage extends StatefulWidget {
  const AiSettingsPage({super.key});

  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  late final AiConfig _config = AiConfig.load();
  late final TextEditingController _endpoint = TextEditingController(text: _config.endpoint);
  late final TextEditingController _model = TextEditingController(text: _config.model);
  late final TextEditingController _key = TextEditingController();
  bool _testing = false;

  @override
  void dispose() {
    _endpoint.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  /// 立刻发一句最小请求，把服务端原话带回来，方便判断是 Key、地址还是模型的问题。
  Future<void> _test() async {
    final config = AiConfig(
      endpoint: _endpoint.text.trim(),
      model: _model.text.trim(),
      apiKey: _key.text.trim().isEmpty ? _config.apiKey : _key.text.trim(),
    );
    final error = config.validate();
    if (error != null) {
      showMessage(context, error);
      return;
    }
    setState(() => _testing = true);
    try {
      final result = await AiClient.testConnection(config);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('连接正常'),
          content: SelectableText(result),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('好'))],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('连接失败'),
          content: SelectableText(e is RainException ? e.message : '$e'),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('好'))],
        ),
      );
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    final config = AiConfig(
      endpoint: _endpoint.text.trim(),
      model: _model.text.trim(),
      apiKey: _config.apiKey,
      attachSlideImage: _config.attachSlideImage,
      autoFill: _config.autoFill,
      autoSubmit: _config.autoSubmit,
      submitDelaySeconds: _config.submitDelaySeconds,
    );
    final error = config.validate();
    if (error != null) {
      showMessage(context, error);
      return;
    }
    final typedKey = _key.text.trim();
    if (typedKey.isNotEmpty) config.apiKey = typedKey;
    await config.save();
    var cloudNote = '';
    final cloud = CloudConfig.load();
    if (cloud.configured) {
      try {
        await CloudApi(cloud).syncAnswerAi(
          endpoint: config.endpoint,
          model: config.model,
          apiKey: config.apiKey,
        );
        cloudNote = '，已同步到云端答题';
      } catch (e) {
        cloudNote = '（云端同步失败：${e is RainException ? e.message : e}）';
      }
    }
    if (!mounted) return;
    showMessage(context, '已保存 AI 配置$cloudNote');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('AI 答题配置')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _endpoint,
            decoration: const InputDecoration(
              labelText: '接口地址',
              hintText: 'https://example.com/v1',
              helperText: '填 Base URL 或完整的 /chat/completions 地址，必须 HTTPS',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _model,
            decoration: const InputDecoration(
              labelText: '模型名称',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _key,
            obscureText: true,
            decoration: InputDecoration(
              labelText: 'API Key',
              hintText: _config.apiKey.isEmpty ? '可留空' : '已保存，留空表示保留',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            value: _config.attachSlideImage,
            onChanged: (value) => setState(() => _config.attachSlideImage = value),
            title: const Text('分析时附带课件图片'),
            subtitle: const Text('本机缩放为最长边 1280 的 JPEG 后内联发送'),
          ),
          SwitchListTile(
            value: _config.autoFill,
            onChanged: (value) => setState(() => _config.autoFill = value),
            title: const Text('分析后自动填入草稿'),
            subtitle: const Text('只填草稿，仍需你自己点提交'),
          ),
          SwitchListTile(
            value: _config.autoSubmit,
            onChanged: (value) => setState(() => _config.autoSubmit = value),
            title: const Text('题目开放时自动提交缓存答案'),
            subtitle: const Text('提前分析过的题目，在老师开放时直接填入并提交'),
          ),
          ListTile(
            enabled: _config.autoSubmit,
            leading: const Icon(Icons.timer_outlined),
            title: const Text('自动提交延时'),
            subtitle: Text(
              _config.autoSubmit
                  ? (_config.effectiveDelaySeconds == 0
                      ? '开题后立即提交'
                      : '开题后等待 ${_config.effectiveDelaySeconds} 秒，期间可以取消')
                  : '打开上面的开关后可设置',
            ),
            trailing: DropdownButton<int>(
              value: _config.effectiveDelaySeconds,
              underline: const SizedBox.shrink(),
              onChanged: _config.autoSubmit
                  ? (value) {
                      if (value == null) return;
                      setState(() => _config.submitDelaySeconds = value);
                    }
                  : null,
              items: const [0, 3, 5, 10, 20, 30, 60]
                  .map((e) => DropdownMenuItem(value: e, child: Text(e == 0 ? '立即' : '$e 秒')))
                  .toList(),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(onPressed: _save, icon: const Icon(Icons.save), label: const Text('保存')),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _testing ? null : _test,
            icon: _testing
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.network_check),
            label: const Text('测试连接'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              await AiConfig.clear();
              setState(() {
                _config.endpoint = '';
                _config.model = '';
                _config.apiKey = '';
                _endpoint.text = '';
                _model.text = '';
              });
              if (mounted) showMessage(context, '已清除 AI 配置');
            },
            icon: const Icon(Icons.delete_outline),
            label: const Text('清除 AI 配置'),
          ),
          const SizedBox(height: 16),
          Text(
            '题目与图片会发送给你配置的服务商。AI 结果可能出错，提交前请自行核对。'
            '不支持自动重试或切换服务商。',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
        ],
      ),
    );
  }
}

class LogPage extends StatefulWidget {
  const LogPage({super.key});

  @override
  State<LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<LogPage> {
  StreamSubscription<void>? _subscription;

  @override
  void initState() {
    super.initState();
    _subscription = Log.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: Log.dump()));
    if (mounted) showMessage(context, '已复制 ${Log.lines.length} 条日志');
  }

  Future<void> _clear() async {
    await Log.clear();
    if (mounted) showMessage(context, '日志已清空');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('运行日志'),
        actions: [
          IconButton(tooltip: '复制全部', onPressed: _copy, icon: const Icon(Icons.copy_all)),
          IconButton(tooltip: '清空', onPressed: _clear, icon: const Icon(Icons.delete_outline)),
        ],
      ),
      body: Column(
        children: [
          Card(
            margin: const EdgeInsets.all(12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('日志文件', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 4),
                  SelectableText(
                    Log.filePath ?? '日志文件不可用（仍可在本页复制）',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'iOS：打开「文件」App → 我的 iPhone → 雨课堂助手 → logs → app.log，'
                    '可以直接把这个文件发给别人。日志里不含 Cookie、令牌与请求体。',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Log.lines.isEmpty
                ? const Center(child: Text('还没有日志'))
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    itemCount: Log.lines.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final line = Log.lines[index];
                      final color = switch (line.level) {
                        'E' => theme.colorScheme.error,
                        'W' => theme.colorScheme.tertiary,
                        _ => null,
                      };
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(
                          line.toString(),
                          style: TextStyle(fontSize: 12, fontFamily: 'monospace', color: color),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
