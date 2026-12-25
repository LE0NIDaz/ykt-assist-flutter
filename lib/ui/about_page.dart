import 'package:flutter/material.dart';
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
              ],
            ),
          ),
          const SizedBox(height: 20),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Text(
              '雨课堂助手永远免费开源。如果你是在任何地方“花钱买到”的，说明你被骗了，请立即退款。\n'
              '任何收费版本均为二次打包的诈骗版本，与本项目无关。',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 16),
          Text('反倒卖', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
            '本项目完全免费开源，没有授权任何第三方售卖、代装、代充或收费提供使用。'
            '唯一发布地址见下方「本项目源码」；遇到收费版本请对照原地址并向平台举报。',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 20),
          Text('来源与授权', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text('本项目派生自（感谢原作者）：', style: theme.textTheme.bodySmall),
          _link(context, 'FirmPluvia/ykt_assistant', _upstreamPort),
          Text(
            '独立 Android 雨课堂客户端（标准 / 荷塘 / 长江 / 黄河），支持签到入课、位置签到、AI 答题、'
            '动态与 PPT、定时签到与多账号同步，GPL-3.0。本项目 Android 端基础功能与协议细节主要来自它。',
            style: theme.textTheme.bodySmall,
          ),
          _link(context, 'AneryCoft/course_helper', _upstreamSkeleton),
          Text(
            '学习通 + 雨课堂课程管理工具，支持多账号操作、学习通签到/随堂练习、雨课堂动态二维码与位置签到、'
            'PPT 展示与课堂答题（延时提交），GPL-3.0。本项目部分交互与多账号同步思路参考了它。',
            style: theme.textTheme.bodySmall,
          ),
          Text('本项目源码：', style: theme.textTheme.bodySmall),
          _link(context, 'LE0NIDaz/ykt-assist-flutter', _selfRepo),
          const SizedBox(height: 8),
          Text(
            '本项目以 GPL-3.0 发布。按 GPL-3.0 要求，分发本程序的二进制时须同时提供完整对应源码（见上方链接）。'
            '本程序为非商业免费分享，不提供任何担保。',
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
            '仅供个人学习与技术交流，请勿用于商业用途、作弊、代考、批量代签或倒卖；请遵守所在学校及平台的规定。\n'
            '使用本程序产生的任何后果（包括但不限于账号被风控、限制或封禁、数据丢失、功能失效）由使用者自行承担；'
            '软件按「现状」提供，不附带任何明示或默示的担保。本程序不保存密码，登录 Cookie 与课堂凭证保存在本机应用沙盒内。',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
        ],
      ),
    );
  }
}
