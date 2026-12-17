import 'package:flutter/material.dart';

import '../core/http.dart';
import '../core/servers.dart';
import '../models/user.dart';
import '../state/accounts.dart';
import '../state/credentials.dart';
import 'about_page.dart';
import 'login_page.dart';
import 'settings_page.dart';
import 'widgets.dart';

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  @override
  void initState() {
    super.initState();
    AccountStore.instance.revision.addListener(_refresh);
  }

  @override
  void dispose() {
    AccountStore.instance.revision.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _addAccount() async {
    final store = AccountStore.instance;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => LoginPage(server: store.server)),
    );
    _refresh();
  }

  Future<void> _switchTo(RainUser user) async {
    if (user.storageId == AccountStore.instance.current?.storageId) return;
    // 切换前校验保存的 Cookie 是否仍然有效。
    final http = await RainHttp.forUser(user.server, user.uid);
    try {
      final profile = await http.json('/v/course_meta/user_info');
      if (!profile.ok) {
        throw Exception(profile.message ?? '登录状态失效');
      }
      await AccountStore.instance.switchTo(user);
      if (!mounted) return;
      showMessage(context, '已切换到 ${user.name}');
    } catch (e) {
      if (!mounted) return;
      showMessage(context, '切换失败：$e，请重新登录该账号');
    }
  }

  Future<void> _logoutCurrent() async {
    final store = AccountStore.instance;
    final user = store.current;
    if (user == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('退出当前账号'),
        content: Text('将移除 ${user.name} 的登录状态与本机课堂凭证，其它账号保留。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('退出')),
        ],
      ),
    );
    if (confirmed != true) return;
    await CredentialStore.clearFor(user.server, user.uid);
    await RainHttp.forget(user.server, user.uid);
    await store.remove(user);
    if (!mounted) return;
    _refresh();
  }

  Future<void> _removeAccount(RainUser user) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除账号'),
        content: Text('从本机移除 ${user.name}？本机保存的课堂凭证也会一起删除。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ],
      ),
    );
    if (confirmed != true) return;
    await CredentialStore.clearFor(user.server, user.uid);
    await RainHttp.forget(user.server, user.uid);
    await AccountStore.instance.remove(user);
    if (!mounted) return;
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final store = AccountStore.instance;
    final current = store.current;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('我的')),
      body: ListView(
        children: [
          if (current == null)
            Card(
              margin: const EdgeInsets.all(16),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('还没有登录', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    const Text('登录后可以查看正在上课的课堂、签到、答题与课件。'),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _addAccount,
                      icon: const Icon(Icons.login),
                      label: const Text('登录雨课堂'),
                    ),
                  ],
                ),
              ),
            )
          else
            Card(
              margin: const EdgeInsets.all(16),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 26,
                      backgroundImage: current.avatar == null ? null : NetworkImage(current.avatar!),
                      child: current.avatar == null ? const Icon(Icons.person) : null,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(current.name, style: theme.textTheme.titleMedium),
                          const SizedBox(height: 2),
                          Text(
                            '${current.server.label}${current.school == null ? '' : ' · ${current.school}'}',
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                          ),
                        ],
                      ),
                    ),
                    TextButton(onPressed: _logoutCurrent, child: const Text('退出')),
                  ],
                ),
              ),
            ),
          if (current != null)
            ListTile(
              leading: const Icon(Icons.swap_horiz),
              title: const Text('切换默认服务器'),
              subtitle: Text('当前：${store.server.label}'),
              onTap: () async {
                final selected = await showDialog<RainServer>(
                  context: context,
                  builder: (context) => SimpleDialog(
                    title: const Text('默认服务器'),
                    children: RainServer.values
                        .map((e) => SimpleDialogOption(
                              onPressed: () => Navigator.pop(context, e),
                              child: Text(e.label),
                            ))
                        .toList(),
                  ),
                );
                if (selected != null) {
                  await store.setDefaultServer(selected);
                  if (mounted) setState(() {});
                }
              },
            ),
          const SectionTitle('账号'),
          if (store.users.isEmpty)
            const ListTile(title: Text('暂无已保存账号'), subtitle: Text('登录后会出现在这里'))
          else
            ...store.users.map(
              (user) => ListTile(
                leading: CircleAvatar(
                  backgroundImage: user.avatar == null ? null : NetworkImage(user.avatar!),
                  child: user.avatar == null ? const Icon(Icons.person, size: 18) : null,
                ),
                title: Text(user.name),
                subtitle: Text(user.server.label),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (user.storageId == store.current?.storageId)
                      const Chip(label: Text('当前'), visualDensity: VisualDensity.compact)
                    else
                      TextButton(onPressed: () => _switchTo(user), child: const Text('切换')),
                    IconButton(
                      tooltip: '删除',
                      onPressed: () => _removeAccount(user),
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ),
              ),
            ),
          ListTile(
            leading: const Icon(Icons.add),
            title: const Text('添加账号'),
            subtitle: const Text('支持扫码与 Cookie，同一服务器可多账号'),
            onTap: _addAccount,
          ),
          const Divider(),
          const SectionTitle('设置'),
          ListTile(
            leading: const Icon(Icons.tune),
            title: const Text('请求与同步设置'),
            subtitle: const Text('User-Agent、Cookie、多账号同步'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SettingsPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.smart_toy_outlined),
            title: const Text('AI 答题配置'),
            subtitle: const Text('兼容 OpenAI Chat Completions 的接口'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AiSettingsPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('关于'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AboutPage()),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
