import 'dart:math';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/cloud_api.dart';
import '../core/errors.dart';
import '../core/http.dart';
import '../core/log.dart';
import '../models/user.dart';
import '../state/accounts.dart';
import '../state/ai.dart';
import '../state/cloud_config.dart';
import 'cloud_schedule.dart';
import 'widgets.dart';


const _deployUrl = 'https://deploy.workers.cloudflare.com/?url=https://github.com/LE0NIDaz/ykt-cloud-deploy';
const _guideUrl = 'https://github.com/LE0NIDaz/ykt-cloud-deploy#%E4%B8%80%E9%94%AE%E9%83%A8%E7%BD%B2';

/// 云端签到设置：填服务器地址 + 口令，上传凭据，查看服务端自检与状态。
class CloudPage extends StatefulWidget {
  const CloudPage({super.key});

  @override
  State<CloudPage> createState() => _CloudPageState();
}

class _CloudPageState extends State<CloudPage> {
  late CloudConfig _config = CloudConfig.load();
  late final TextEditingController _url = TextEditingController(text: _config.baseUrl);
  late final TextEditingController _token = TextEditingController(text: _config.token);

  bool _busy = false;
  int _delaySeconds = 0;
  bool _windowEnabled = false;
  String _windowStart = '08:00';
  String _windowEnd = '22:00';

  /// 草稿：改动先留在本地，点底部“保存”才一次性提交。
  String _draftMode = 'auto';
  final Map<String, bool> _draftAccounts = {};
  bool _dirty = false;

  /// 云端答题（实验）开关与 AI 配置同步状态。
  bool _answerEnabled = false;
  bool _answerHasKey = false;

  String get _mode => _draftMode;
  List<ScheduleTask> _tasks = [];
  List<CloudCheckItem>? _checks;
  Map<String, dynamic>? _status;
  String? _error;

  @override
  void initState() {
    super.initState();
    // 进入页面自动拉一次状态（模式、时间表等），免得退出重进后看不到时间表
    if (_config.configured) _refreshStatus();
  }

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  CloudConfig get _current => CloudConfig(baseUrl: _url.text, token: _token.text);

  Future<void> _saveAndRun(Future<void> Function(CloudApi api) action) async {
    final config = _current;
    if (!config.configured) {
      setState(() => _error = '请先填写服务器地址和口令');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await config.save();
      _config = config;
      await action(CloudApi(config));
    } on RainException catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _randomToken() {
    const chars = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final r = Random.secure();
    return List.generate(16, (_) => chars[r.nextInt(chars.length)]).join();
  }

  /// 已部署好的 Worker：粘贴地址后自动生成口令、调 /setup 设置并连接。
  Future<void> _autoInit() async {
    final raw = _url.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = '先把部署好的 Worker 地址粘贴到「服务器地址」里');
      return;
    }
    final base = CloudConfig(baseUrl: raw, token: '').normalizedUrl;
    final token = _randomToken();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final api = CloudApi(CloudConfig(baseUrl: base, token: token));
      final err = await api.setup(token);
      if (err != null) {
        if (mounted) {
          setState(() {
            _error = '自动设置口令失败：$err（如果之前设过口令，直接在下面填口令再点「连接并自检」）';
          });
        }
        return;
      }
      _url.text = base;
      _token.text = token;
      final config = CloudConfig(baseUrl: base, token: token);
      await config.save();
      _config = config;
      final items = await api.health();
      final status = await api.status();
      if (!mounted) return;
      setState(() {
        _checks = items;
        _status = status;
        if (!_dirty) _applyDraft(status);
      });
      showMessage(context, '已自动设置口令并连接');
    } on RainException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testConnection() => _saveAndRun((api) async {
        final items = await api.health();
        final status = await api.status();
        if (!mounted) return;
        setState(() {
          _checks = items;
          _status = status;
          if (!_dirty) _applyDraft(status);
        });
      });

  /// 多账号时勾选要上传的账号（可多选，默认全选）；服务器按账号名合并，不会顶掉别人。
  Future<List<RainUser>> _pickAccounts() async {
    final users = AccountStore.instance.users;
    if (users.isEmpty) return const [];
    if (users.length == 1) return users;
    final selected = <String>{for (final u in users) u.storageId};
    final result = await showDialog<List<RainUser>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('选择要上传的账号（可多选）'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final user in users)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: selected.contains(user.storageId),
                    title: Text(user.name.isEmpty ? user.uid : user.name),
                    subtitle: Text(user.server.storageKey, style: const TextStyle(fontSize: 11)),
                    onChanged: (value) => setLocal(() {
                      if (value == true) {
                        selected.add(user.storageId);
                      } else {
                        selected.remove(user.storageId);
                      }
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                users.where((u) => selected.contains(u.storageId)).toList(),
              ),
              child: const Text('上传'),
            ),
          ],
        ),
      ),
    );
    return result ?? const [];
  }

  Future<void> _upload() async {
    final users = await _pickAccounts();
    if (users.isEmpty) {
      if (mounted) setState(() => _error = '没有可上传的账号，请先登录');
      return;
    }
    await _saveAndRun((api) async {
      var okCount = 0;
      final failed = <String>[];
      for (final user in users) {
        final label = user.name.isEmpty ? user.uid : user.name;
        try {
          final http = await RainHttp.forUser(user.server, user.uid);
          final cookie = http.cookies.headerFor(Uri.parse(user.server.baseUrl));
          if (cookie.isEmpty) {
            failed.add('$label（没有 cookie）');
            continue;
          }
          await api.register(
            name: label,
            cookie: cookie,
            domain: user.server.host,
            uid: user.uid,
          );
          okCount += 1;
        } catch (e) {
          failed.add('$label（$e）');
        }
      }
      final summary = failed.isEmpty ? '已上传 $okCount 个账号' : '已上传 $okCount 个，失败：${failed.join('、')}';
      Log.i('云端上传：$summary');
      if (!mounted) return;
      showMessage(context, summary);
      // 刷新状态，让账号列表和「最近记录」立刻看到这次上传
      await _refreshStatus();
    });
  }

  List<CloudAccount> get _accounts =>
      _status == null ? const [] : _accountsFromStatus(_status!);

  List<CloudAccount> _accountsFromStatus(Map<String, dynamic> status) {
    final raw = status['accounts'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => CloudAccount(
              name: (e['name'] ?? '').toString(),
              domain: (e['domain'] ?? '').toString(),
              enabled: e['enabled'] != false,
            ))
        .toList();
  }

  /// 服务端返回的是 ISO/UTC 时间，这里转成本机时区显示。
  String _formatTime(dynamic value) {
    final text = (value ?? '').toString();
    final parsed = DateTime.tryParse(text);
    if (parsed == null) return text;
    final local = parsed.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.month}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  void _applyAnswerStatus(Map<String, dynamic> status) {
    final answer = status['answer'];
    if (answer is Map) {
      _answerEnabled = answer['enabled'] == true;
      _answerHasKey = answer['hasKey'] == true;
    }
  }

  Future<void> _toggleAnswer(bool value) async {
    setState(() => _busy = true);
    try {
      final api = CloudApi(_config);
      if (value) {
        // 顺手把本机保存的 AI 配置同步过去，省得用户忘记先点保存。
        final ai = AiConfig.load();
        if (ai.configured) {
          await api.syncAnswerAi(
            endpoint: ai.endpoint,
            model: ai.model,
            apiKey: ai.apiKey,
          );
        }
      }
      await api.setAnswerEnabled(value);
      await _refreshStatus();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshStatus() async {
    try {
      final status = await CloudApi(_config).status();
      if (!mounted) return;
      setState(() {
        _status = status;
        if (!_dirty) _applyDraft(status);
        _applyAnswerStatus(status);
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  void _applyDraft(Map<String, dynamic> status) {
    final mode = status['mode'];
    _draftMode = (mode is String && const ['auto', 'qr', 'off'].contains(mode))
        ? mode
        : (status['enabled'] == false ? 'off' : 'auto');
    _delaySeconds = (status['delaySeconds'] is num) ? (status['delaySeconds'] as num).toInt() : 0;
    final window = status['window'];
    if (window is Map) {
      _windowEnabled = window['enabled'] == true;
      _windowStart = (window['start'] ?? '08:00').toString();
      _windowEnd = (window['end'] ?? '22:00').toString();
    }
    final rawTasks = status['tasks'];
    _tasks = rawTasks is List
        ? rawTasks
            .whereType<Map>()
            .map((e) => ScheduleTask.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : [];
    _draftAccounts
      ..clear()
      ..addEntries(_accountsFromStatus(status).map((a) => MapEntry(a.name, a.enabled)));
    _applyAnswerStatus(status);
    _dirty = false;
  }

  Future<void> _saveAll() async {
    setState(() => _busy = true);
    try {
      await CloudApi(_config).saveSettings(
        mode: _draftMode,
        accounts: Map<String, bool>.from(_draftAccounts),
        delaySeconds: _delaySeconds,
        windowEnabled: _windowEnabled,
        start: _windowStart,
        end: _windowEnd,
        tasks: _tasks.map((e) => e.toJson()).toList(),
      );
      _dirty = false;
      await _refreshStatus();
      if (mounted) showMessage(context, '已保存');
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickTime({required bool isStart}) async {
    final parts = (isStart ? _windowStart : _windowEnd).split(':');
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: int.tryParse(parts.first) ?? 8,
        minute: int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0,
      ),
    );
    if (picked == null) return;
    final text = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() {
      if (isStart) {
        _windowStart = text;
      } else {
        _windowEnd = text;
      }
      _dirty = true;
    });
  }

  Future<void> _editTask([ScheduleTask? task]) async {
    final result = await Navigator.of(context).push<ScheduleTask>(
      MaterialPageRoute(
        builder: (_) => ScheduleTaskPage(config: _config, initial: task),
      ),
    );
    if (result == null) return;
    setState(() {
      final index = _tasks.indexWhere((e) => e.id == result.id);
      if (index >= 0) {
        _tasks[index] = result;
      } else {
        _tasks.add(result);
      }
      _dirty = true;
    });
  }

  Future<void> _deleteTask(ScheduleTask task) async {
    setState(() {
      _tasks = _tasks.where((e) => e.id != task.id).toList();
      _dirty = true;
    });
  }

  String get _delayLabel {
    if (_delaySeconds == 0) return '立即（下一次轮询就签）';
    if (_delaySeconds < 60) return '$_delaySeconds 秒';
    final minutes = _delaySeconds ~/ 60;
    final rest = _delaySeconds % 60;
    return rest == 0 ? '$minutes 分钟' : '$minutes 分 $rest 秒';
  }


  Future<void> _openUrl(String url) async {
    final uri = Uri.parse(url);
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) showMessage(context, '打不开浏览器，请手动访问：$url');
    } catch (_) {
      if (mounted) showMessage(context, '打不开浏览器，请手动访问：$url');
    }
  }

  void _showGuide() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('怎么用'),
        content: const SingleChildScrollView(
          child: Text(
            '① 点「一键部署」→ 用 GitHub 登录 → 授权 Cloudflare → 确认部署（约 1–2 分钟）\n\n'
            '② 部署完把 Worker 地址（https://xxx.workers.dev）粘贴到下面「服务器地址」\n\n'
            '③ 点「自动设置口令并连接」：会自动生成口令、设置好并完成自检\n'
            '    （也可以用浏览器打开这个地址，在页面里自己设一个口令，再回来填）\n\n'
            '④ 自检通过后点「上传凭据」，之后就可以开始云端签到了',
          ),
        ),
        actions: [
          TextButton(onPressed: () => _openUrl(_guideUrl), child: const Text('打开网页版教程')),
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('知道了')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('云端签到')),
      bottomNavigationBar: _status == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton.icon(
                  onPressed: _busy || !_dirty ? null : _saveAll,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(_dirty ? '保存设置' : '设置已保存'),
                ),
              ),
            ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '服务器跑在 Cloudflare 上（免费、不用开电脑）。'
            '没部署过就先点「一键部署」，按提示授权即可；部署完把地址粘贴到下面，点「自动设置口令并连接」。',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => _openUrl(_deployUrl),
                  icon: const Icon(Icons.rocket_launch_outlined),
                  label: const Text('一键部署'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _showGuide(),
                  icon: const Icon(Icons.menu_book_outlined),
                  label: const Text('使用教程'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _autoInit,
              icon: const Icon(Icons.auto_fix_high_outlined),
              label: const Text('自动设置口令并连接'),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _url,
            decoration: const InputDecoration(
              labelText: '服务器地址',
              hintText: 'http://192.168.1.10:8765',
              border: OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _token,
            decoration: const InputDecoration(
              labelText: '访问口令',
              hintText: '启动服务器时的 --token',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _testConnection,
                  icon: const Icon(Icons.network_check),
                  label: const Text('连接并自检'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : _upload,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('上传凭据'),
                ),
              ),
            ],
          ),
          if (_busy) const Padding(
            padding: EdgeInsets.only(top: 16),
            child: LinearProgressIndicator(),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            ),
          if (_checks != null) ...[
            const SizedBox(height: 20),
            Text('服务端自检', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            for (final item in _checks!)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  item.ok ? Icons.check_circle : Icons.error_outline,
                  color: item.ok ? Colors.green : theme.colorScheme.error,
                  size: 20,
                ),
                title: Text(item.name),
                subtitle: Text(item.detail),
                trailing: item.ms > 0 ? Text('${item.ms}ms', style: theme.textTheme.labelSmall) : null,
              ),
          ],
          if (_status != null) ...[
            const SizedBox(height: 12),
            Text('模式', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              (() {
                switch (_mode) {
                  case 'qr':
                    return '扫码同步：服务器不再定时检查课程，只在收到二维码原文时统一签到（适合老师开动态二维码的课）。';
                  case 'off':
                    return '已关闭：服务器不做任何签到，已上传的凭据仍保留。';
                  default:
                    return '自动检测：服务器在关键时段数秒检查一次（其余时间约 15~60 秒），发现开课就按延时/时间表签到（动态二维码课堂会被拒绝）。';
                }
              })(),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final entry in const [
                  ('auto', '自动检测'),
                  ('qr', '扫码同步'),
                  ('off', '关闭'),
                ])
                  ChoiceChip(
                    label: Text(entry.$2),
                    selected: _mode == entry.$1,
                    onSelected: _busy
                        ? null
                        : (_) => setState(() {
                              _draftMode = entry.$1;
                              _dirty = true;
                            }),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            for (final account in _accounts)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  account.enabled ? Icons.check_circle : Icons.pause_circle_outline,
                  size: 20,
                  color: account.enabled ? Colors.green : theme.colorScheme.outline,
                ),
                title: Text(account.name.isEmpty ? '我的账号' : account.name),
                subtitle: Text(account.domain),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Switch(
                      value: _draftAccounts[account.name] ?? account.enabled,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() {
                                _draftAccounts[account.name] = value;
                                _dirty = true;
                              }),
                    ),
                    IconButton(
                      tooltip: '删除这个账号的凭据',
                      onPressed: _busy
                          ? null
                          : () async {
                              final ok = await showDialog<bool>(
                                context: context,
                                builder: (context) => AlertDialog(
                                  title: const Text('删除凭据？'),
                                  content: Text('服务器会删除 ${account.name} 的 cookie，之后不再为它签到。'),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(context, false),
                                      child: const Text('取消'),
                                    ),
                                    FilledButton(
                                      onPressed: () => Navigator.pop(context, true),
                                      child: const Text('删除'),
                                    ),
                                  ],
                                ),
                              );
                              if (ok != true) return;
                              setState(() => _busy = true);
                              try {
                                await CloudApi(_config).removeAccount(account.name);
                                await _refreshStatus();
                              } catch (e) {
                                if (mounted) setState(() => _error = '$e');
                              } finally {
                                if (mounted) setState(() => _busy = false);
                              }
                            },
                      icon: const Icon(Icons.delete_outline, size: 20),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _answerEnabled,
              onChanged: _busy ? null : _toggleAnswer,
              title: const Text('云端答题（实验）'),
              subtitle: Text(
                _answerHasKey
                    ? 'AI 配置已同步；提前分析课件题目，开题后自动提交'
                    : '先在「AI 答题配置」保存 AI 配置（会自动同步到云端）',
              ),
            ),
            if (_mode == 'auto') ...[
            const SizedBox(height: 16),
            Text('定时与延时', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              '发现开课后等一会儿再签，避免"秒签"太显眼。'
              '服务器在关键时段几秒就会检查一次（其余时间约 15~60 秒），实际延时接近设定值。',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Text('延时：$_delayLabel', style: theme.textTheme.bodyMedium),
            Slider(
              value: _delaySeconds.toDouble().clamp(0, 1800),
              max: 1800,
              divisions: 60,
              label: _delayLabel,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _delaySeconds = (value / 30).round() * 30),
              onChangeEnd: (_) => setState(() => _dirty = true),
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final preset in [0, 60, 120, 300, 600])
                  ChoiceChip(
                    label: Text(preset == 0 ? '立即' : '${preset ~/ 60} 分钟'),
                    selected: _delaySeconds == preset,
                    onSelected: _busy
                        ? null
                        : (_) => setState(() {
                            _delaySeconds = preset;
                            _dirty = true;
                          }),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _windowEnabled,
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                        _windowEnabled = value;
                        _dirty = true;
                      }),
              title: const Text('只在指定时段签到'),
              subtitle: Text(
                _windowEnabled ? '$_windowStart - $_windowEnd 之外不签到' : '全天都可以签',
              ),
            ),
            if (_windowEnabled)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy ? null : () => _pickTime(isStart: true),
                      child: Text('开始 $_windowStart'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy ? null : () => _pickTime(isStart: false),
                      child: Text('结束 $_windowEnd'),
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Text('签到时间表', style: theme.textTheme.titleSmall),
                const Spacer(),
                TextButton.icon(
                  onPressed: _busy ? null : () => _editTask(),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('新增'),
                ),
              ],
            ),
            Text(
              _tasks.isEmpty
                  ? '没有时间表时全天都在检查。加一条之后，只在设定时间前后检查指定课程。'
                  : '只在下面这些时间段检查；没配课程的任务对全部课程生效。',
              style: theme.textTheme.bodySmall,
            ),
            for (final task in _tasks)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  task.enabled ? Icons.event_available : Icons.event_busy,
                  color: task.enabled ? theme.colorScheme.primary : theme.colorScheme.outline,
                ),
                title: Text('${task.weekdayLabel} ${task.time}'),
                subtitle: Text(task.courseLabel, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Switch(
                      value: task.enabled,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() {
                                task.enabled = value;
                                _dirty = true;
                              }),
                    ),
                    IconButton(
                      tooltip: '删除',
                      onPressed: _busy ? null : () => _deleteTask(task),
                      icon: const Icon(Icons.delete_outline, size: 20),
                    ),
                  ],
                ),
                onTap: _busy ? null : () => _editTask(task),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Text('最近记录', style: theme.textTheme.titleSmall),
                const Spacer(),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          setState(() => _busy = true);
                          try {
                            await CloudApi(_config).clearEvents();
                            await _refreshStatus();
                          } catch (e) {
                            if (mounted) setState(() => _error = '$e');
                          } finally {
                            if (mounted) setState(() => _busy = false);
                          }
                        },
                  child: const Text('清空'),
                ),
              ],
            ),
            for (final event in ((_status!['events'] as List?) ?? const []).take(8))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '${_formatTime(event['time'])}  ${event['detail'] ?? ''}',
                  style: theme.textTheme.labelSmall,
                ),
              ),
          ],
        ],
      ),
    );
  }
}


class CloudAccount {
  CloudAccount({required this.name, required this.domain, required this.enabled});

  final String name;
  final String domain;
  final bool enabled;
}
