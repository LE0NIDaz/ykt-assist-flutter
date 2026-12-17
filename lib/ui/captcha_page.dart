import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// 腾讯人机验证凭证。
class CaptchaTicket {
  const CaptchaTicket({required this.ticket, required this.randstr});

  final String ticket;
  final String randstr;
}

/// 腾讯验证码页面。
///
/// 雨课堂的密码 / 短信登录要求带 `ticket` 与 `rand`，它们只能由腾讯验证组件返回。
/// 这里用一个只加载官方脚本的受限 WebView 拿到这两个值，不注入任何账号信息。
class CaptchaPage extends StatefulWidget {
  const CaptchaPage({super.key, this.appId = '2091064951'});

  final String appId;

  @override
  State<CaptchaPage> createState() => _CaptchaPageState();
}

class _CaptchaPageState extends State<CaptchaPage> {
  late final WebViewController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFFF5F6F7))
      ..addJavaScriptChannel('YktCaptcha', onMessageReceived: _onMessage)
      ..setNavigationDelegate(
        NavigationDelegate(
          onWebResourceError: (error) {
            if (!mounted) return;
            setState(() => _error = '验证组件加载失败：${error.description}');
          },
        ),
      )
      ..loadHtmlString(_html(), baseUrl: 'https://www.yuketang.cn');
  }

  void _onMessage(JavaScriptMessage message) {
    Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(message.message);
      if (decoded is! Map) return;
      data = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    final ret = data['ret'];
    if (ret == 0) {
      final ticket = (data['ticket'] ?? '').toString();
      final randstr = (data['randstr'] ?? '').toString();
      if (ticket.isEmpty || randstr.isEmpty) {
        if (mounted) setState(() => _error = '验证凭证为空，请重试');
        return;
      }
      if (!mounted) return;
      Navigator.of(context).pop(CaptchaTicket(ticket: ticket, randstr: randstr));
      return;
    }
    if (!mounted) return;
    setState(() => _error = '未通过人机验证（ret=$ret），请重试');
  }

  String _html() {
    final appId = widget.appId;
    return '''
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
<style>
  html, body { margin: 0; padding: 0; height: 100%; background: #f5f6f7; }
  #tip { font: 14px -apple-system, sans-serif; color: #666; padding: 24px; text-align: center; }
</style>
<script src="https://turing.captcha.qcloud.com/TCaptcha.js"></script>
</head>
<body>
<div id="tip">正在加载人机验证…</div>
<script>
  function report(obj) {
    window.YktCaptcha.postMessage(JSON.stringify(obj));
  }
  function start() {
    try {
      var cap = new TencentCaptcha('$appId', function (res) {
        report({ret: res.ret, ticket: res.ticket || '', randstr: res.randstr || ''});
      }, {});
      cap.show();
      document.getElementById('tip').innerText = '请完成下方的安全验证';
    } catch (e) {
      report({ret: -1, error: String(e)});
    }
  }
  if (document.readyState === 'complete') { start(); }
  else { window.addEventListener('load', start); }
</script>
</body>
</html>''';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('人机验证'),
        actions: [
          IconButton(
            tooltip: '重新加载',
            onPressed: () {
              setState(() => _error = null);
              _controller.loadHtmlString(_html(), baseUrl: 'https://www.yuketang.cn');
            },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            Container(
              width: double.infinity,
              color: Theme.of(context).colorScheme.errorContainer,
              padding: const EdgeInsets.all(12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer)),
            ),
          Expanded(child: WebViewWidget(controller: _controller)),
        ],
      ),
    );
  }
}
