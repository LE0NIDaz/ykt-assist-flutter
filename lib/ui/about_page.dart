import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

const _upstreamPort = 'https://github.com/FirmPluvia/ykt_assistant';
const _upstreamSkeleton = 'https://github.com/AneryCoft/course_helper';
const _selfRepo = 'https://github.com/LE0NIDaz/ykt-assist-flutter';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  Future<void> _open(String url) async {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  Widget _link(BuildContext context, String label, String url) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () => _open(url),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(Icons.link, size: 16, color: theme.colorScheme.primary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: Column(
              children: [
                Icon(Icons.school, size: 56, color: theme.colorScheme.primary),
                const SizedBox(height: 8),
                Text('雨课堂助手', style: theme.textTheme.headlineSmall),
                const SizedBox(height: 4),
                Text('Flutter 版（iOS / Android）', style: theme.textTheme.bodySmall),
                const SizedBox(height: 4),
                Text('非官方客户端，与雨课堂官方无关', style: theme.textTheme.bodySmall),
                const SizedBox(height: 6),
                FutureBuilder<PackageInfo>(
                  future: PackageInfo.fromPlatform(),
                  builder: (context, snapshot) {
                    final info = snapshot.data;
                    if (info == null) return const SizedBox.shrink();
                    return Text(
                      '版本 ${info.version} (${info.buildNumber})',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Text('来源与授权', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text('本项目派生自：', style: theme.textTheme.bodySmall),
          _link(context, 'FirmPluvia/ykt_assistant', _upstreamPort),
          _link(context, 'AneryCoft/course_helper', _upstreamSkeleton),
          Text('本项目源码：', style: theme.textTheme.bodySmall),
          _link(context, 'LE0NIDaz/ykt-assist-flutter', _selfRepo),
          const SizedBox(height: 8),
          Text(
            '本项目以 GPL-3.0 发布。按 GPL-3.0 要求，分发本程序的二进制时须同时提供完整对应源码（见上方链接）。'
            '本程序为非商业免费分享，不提供任何担保。',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          Text(
            '本项目免费开源，安装包只在本仓库 Releases 发布。如果你是从其他渠道付费取得的，建议先核对一下来源。',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 20),
          Text('功能', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          const Text(
            '· 扫码 / Cookie 登录，多账号管理\n'
            '· 课堂 ID 入课、扫码入课、旁听\n'
            '· 动态二维码签到、位置签到（可自定义坐标与随机偏移）\n'
            '· 实时课件跟随、单页保存、图片版 PPTX / ZIP 导出\n'
            '· 课堂答题：单选、多选、投票、填空、主观题、判断\n'
            '· 提前 AI 分析并缓存答案，开放时自动填入或自动提交\n'
            '· 同服务器多账号同步签到与答题（主观题可各生成不同答案）\n'
            '· 定时刷新课程并自动入课、云端定时签到',
          ),
          const SizedBox(height: 20),
          Text(
            '免责声明：本程序为非官方第三方工具，与雨课堂、学堂在线及其关联方没有任何关系，未获其授权或认可。'
            '仅供个人学习与技术交流，请勿用于商业用途、作弊、代考、批量代签；请遵守所在学校及平台的规定。\n'
            '使用本程序产生的任何后果（包括但不限于账号被风控、限制或封禁、数据丢失、功能失效）由使用者自行承担；'
            '软件按「现状」提供，不附带任何明示或默示的担保。本程序不保存密码，登录 Cookie 与课堂凭证保存在本机应用沙盒内。',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
        ],
      ),
    );
  }
}
