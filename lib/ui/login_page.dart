import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../api/auth.dart';
import '../core/classroom_prefs.dart';
import '../core/errors.dart';
import '../core/http.dart';
import '../core/prefs.dart';
import '../core/servers.dart';
import '../core/session_bus.dart';
import '../models/user.dart';
import '../state/accounts.dart';
import 'captcha_page.dart';
import 'widgets.dart';

enum LoginMode { qr, password, sms, cookie }

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.server});

  /// 添加账号时可指定目标服务器。
  final RainServer? server;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  late RainServer _server = widget.server ?? AccountStore.instance.server;
  /// 默认用短信登录：二维码要在另一台设备上扫，手机上不现实。
  LoginMode _mode = LoginMode.sms;

  final _cookieController = TextEditingController();
  final _accountController = TextEditingController();
  final _passwordController = TextEditingController();
  final _phoneController = TextEditingController();
  final _smsCodeController = TextEditingController();

  LoginQr? _qr;
  bool _loadingQr = false;
  bool _waiting = false;
  bool _submitting = false;
  bool _sendingCode = false;
  String? _error;
  int _qrRound = 0;
  int _qrAutoRefreshes = 0;
  bool _suggestSmsLogin = false;
  bool _keepAliveForQr = false;
  CancelToken? _qrCancel;

  CaptchaTicket? _captcha;
  RainHttp? _authHttp;

  Timer? _cooldownTimer;
  int _cooldown = 0;

  @override
  void initState() {
    super.initState();
    if (_mode == LoginMode.qr) _loadQr();
  }

  @override
  void dispose() {
    _qrCancel?.cancel('dispose');
    // 离开登录页就关掉为扫码临时开的保活。
    if (_keepAliveForQr) BackgroundKeepAlive.stop();
    _cooldownTimer?.cancel();
    _cookieController.dispose();
    _accountController.dispose();
    _passwordController.dispose();
    _phoneController.dispose();
    _smsCodeController.dispose();
    super.dispose();
  }

  /// 密码 / 短信流程共用一个临时会话，避免验证码与登录落在不同会话里。
  RainHttp get _authClient => _authHttp ??= RainHttp.temporary(_server);

  void _resetAuthSession() {
    _authHttp = null;
    _captcha = null;
  }

  void _startCooldown() {
    _cooldownTimer?.cancel();
    setState(() => _cooldown = 60);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() => _cooldown = _cooldown > 0 ? _cooldown - 1 : 0);
      if (_cooldown == 0) timer.cancel();
    });
  }

  void _setError(Object e) {
    final text = e is RainException ? e.message : '$e';
    // 50046 是服务端统一报的"验证码错误"：密码登录时它实际指腾讯人机验证没过。
    final captchaCode = e is RainException && e.code == 50046;
    final notFound = e is RainException && e.httpStatus == 404;
    final needsCaptcha = captchaCode ||
        (e is RainException &&
            (e.message.contains('验证') || e.message.contains('ticket') || e.code == 40001));
    if (!mounted) return;
    setState(() {
      _submitting = false;
      _sendingCode = false;
      if (notFound && _mode == LoginMode.password) {
        // 服务端用 404 表示"这个账号没有密码登录方式"，多数同学只能用短信。
        _suggestSmsLogin = true;
        _error = '服务端返回 404：这个账号可能没有开通密码登录。\n'
            '雨课堂的密码登录需要账号在网页端设置过密码；多数人只有短信验证码这条路，'
            '可以点下面的「改用短信登录」。';
      } else if (notFound) {
        _error = '服务端返回 404：检查顶部选的雨课堂服务器是否和你的学校一致。';
      } else if (captchaCode) {
        _error = '服务端返回 50046（验证码错误）。\n'
            '密码登录也要求先通过腾讯人机验证：点下面的「人机验证」，通过后再登录。';
      } else if (needsCaptcha) {
        _error = '$text\n可以先点「人机验证」通过腾讯验证再试。';
      } else {
        _error = text;
      }
    });
  }

  // ---------- 二维码 ----------

  void _resetQr() {
    _qr = null;
    _waiting = false;
    _error = null;
  }

  Future<void> _loadQr() async {
    final round = ++_qrRound;
    // 换码时取消上一轮的长轮询，避免多个 30 秒请求叠在一起。
    _qrCancel?.cancel('new round');
    final cancelToken = CancelToken();
    _qrCancel = cancelToken;
    setState(() {
      _loadingQr = true;
      _resetQr();
    });
    final http = RainHttp.temporary(_server);
    try {
      final qr = await fetchLoginQr(http, cancelToken: cancelToken);
      if (!mounted || round != _qrRound) return;
      // 扫码要切到微信/其它设备，App 一进后台长轮询就断；这里临时开保活。
      if (BackgroundKeepAlive.supported) {
        BackgroundKeepAlive.start();
        _keepAliveForQr = true;
      }
      setState(() {
        _qr = qr;
        _loadingQr = false;
        _waiting = true;
      });
      _startPolling(http, qr, round, cancelToken);
    } catch (e) {
      if (!mounted || round != _qrRound) return;
      setState(() {
        _loadingQr = false;
        _error = e is RainException ? e.message : '$e';
      });
    }
  }

  Future<void> _startPolling(RainHttp http, LoginQr qr, int round, CancelToken cancelToken) async {
    try {
      await waitForQrLogin(http, qr.token, cancelToken: cancelToken);
      if (!mounted || round != _qrRound) return;
      setState(() => _waiting = false);
      final user = await fetchProfileWithRetry(http);
      if (!mounted || round != _qrRound) return;
      _qrCancel?.cancel('logged in');
      await _finishLogin(http, user);
    } catch (e) {
      if (!mounted || round != _qrRound) return;
      // 换码时主动取消旧请求，不当成错误展示。
      if (e is RainException && e.code == -2) return;
      // 雨课堂的二维码只有 30 秒有效期，超时（50001）就自动换一张继续等，
      // 否则用户盯着屏幕看到的其实一直是过期码。
      final timedOut = e is RainException && e.code == 50001;
      if (timedOut && _mode == LoginMode.qr) {
        _qrAutoRefreshes++;
        if (_qrAutoRefreshes <= 40) {
          setState(() {
            _waiting = false;
            _error = null;
          });
          await Future<void>.delayed(const Duration(seconds: 1));
          if (!mounted || round != _qrRound) return;
          _loadQr();
          return;
        }
      }
      setState(() {
        _waiting = false;
        _error = e is RainException
            ? (timedOut ? '二维码连续多次超时，请检查网络，或改用短信验证码 / Cookie 登录' : e.message)
            : '$e';
      });
    }
  }

  Future<void> _finishLogin(RainHttp http, RainUser user) async {
    // 把临时会话的 Cookie 提升为持久会话。
    final persistent = await RainHttp.forUser(user.server, user.uid);
    persistent.cookies.absorbAll(http.cookies);
    await persistent.cookies.persist();
    await AccountStore.instance.add(user);
    SessionBus.reset();
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  // ---------- Cookie ----------

  Future<void> _loginWithCookies() async {
    final text = _cookieController.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '请粘贴 Cookie');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final http = RainHttp.temporary(_server);
    try {
      final user = await loginWithCookies(http, pastedCookies: text);
      await _finishLogin(http, user);
    } catch (e) {
      _setError(e);
    }
  }

  // ---------- 密码 ----------

  Future<void> _loginWithPassword() async {
    final account = _accountController.text.trim();
    final password = _passwordController.text;
    if (account.isEmpty || password.isEmpty) {
      setState(() => _error = '请填写账号和密码');
      return;
    }
    // 密码登录也必须带腾讯人机验证的 ticket，否则服务端返回 50046。
    if (_captcha == null) {
      final ok = await _runCaptcha();
      if (!ok) {
        if (mounted) {
          setState(() => _error = '密码登录需要先完成人机验证（点「人机验证」）');
        }
        return;
      }
    }
    final isEmail = account.contains('@');
    final digits = account.replaceAll(RegExp(r'\D'), '');
    if (!isEmail && digits.length != 11) {
      setState(() => _error = '账号要填 11 位手机号，或邮箱（填学号是登不上的）');
      return;
    }
    // 服务端对没有腾讯验证 ticket 的 /login/app 会直接返回 404，所以先过验证。
    if (_captcha == null) {
      final ok = await _runCaptcha();
      if (!ok || !mounted) {
        if (mounted) setState(() => _error = '需要先完成人机验证');
        return;
      }
    }
    final proof = _captcha!;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await loginWithCredentials(
        _authClient,
        type: isEmail ? 2 : 1,
        phoneNumber: isEmail ? '' : account,
        email: isEmail ? account : '',
        password: password,
        pushDeviceId: DeviceInfo.pushDeviceId,
        ticket: proof.ticket,
        rand: proof.randstr,
      );
      final user = await fetchProfileWithRetry(_authClient);
      await _finishLogin(_authClient, user);
    } catch (e) {
      _setError(e);
    }
  }

  // ---------- 短信 ----------

  Future<void> _sendSmsCode() async {
    final phone = _phoneController.text.trim();
    if (phone.isEmpty) {
      setState(() => _error = '请填写手机号');
      return;
    }
    if (_captcha == null) {
      final ok = await _runCaptcha();
      if (!ok) return;
    }
    setState(() {
      _sendingCode = true;
      _error = null;
    });
    try {
      await sendSmsCode(
        _authClient,
        phoneNumber: phone,
        ticket: _captcha!.ticket,
        rand: _captcha!.randstr,
      );
      if (!mounted) return;
      setState(() => _sendingCode = false);
      _startCooldown();
      showMessage(context, '验证码已发送');
    } catch (e) {
      _setError(e);
    }
  }

  Future<void> _loginWithSms() async {
    final phone = _phoneController.text.trim();
    final code = _smsCodeController.text.trim();
    if (phone.length != 11) {
      setState(() => _error = '请填写 11 位手机号');
      return;
    }
    if (code.isEmpty) {
      setState(() => _error = '请填写短信验证码');
      return;
    }
    // 和发验证码共用同一份人机验证凭证；/login/app 没有 ticket 会返回 404。
    if (_captcha == null) {
      final ok = await _runCaptcha();
      if (!ok || !mounted) {
        if (mounted) setState(() => _error = '需要先完成人机验证');
        return;
      }
    }
    final proof = _captcha!;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await verifySmsCode(_authClient, phoneNumber: phone, code: code);
      await loginWithCredentials(
        _authClient,
        type: 3,
        phoneNumber: phone,
        code: code,
        pushDeviceId: DeviceInfo.pushDeviceId,
        ticket: proof.ticket,
        rand: proof.randstr,
      );
      final user = await fetchProfileWithRetry(_authClient);
      await _finishLogin(_authClient, user);
    } catch (e) {
      _setError(e);
    }
  }

  // ---------- 人机验证 ----------

  Future<bool> _runCaptcha() async {
    final result = await Navigator.of(context).push<CaptchaTicket>(
      MaterialPageRoute(builder: (_) => const CaptchaPage()),
    );
    if (result == null) return false;
    setState(() {
      _captcha = result;
      _error = null;
    });
    return true;
  }

  void _switchMode(LoginMode mode) {
    if (_mode == mode) return;
    final wasQr = _mode == LoginMode.qr;
    setState(() {
      _mode = mode;
      _error = null;
      _submitting = false;
      _sendingCode = false;
    });
    _resetAuthSession();
    // 从扫码切走，就不需要为等待扫码保活了。
    if (wasQr && _keepAliveForQr) {
      BackgroundKeepAlive.stop();
      _keepAliveForQr = false;
    }
    if (mode == LoginMode.qr && _qr == null) _loadQr();
  }

  void _switchServer(RainServer value) {
    _qrRound++;
    _qrAutoRefreshes = 0;
    _qrCancel?.cancel('server switch');
    setState(() {
      _server = value;
      _qr = null;
      _error = null;
      _captcha = null;
      _authHttp = null;
    });
    if (_mode == LoginMode.qr) _loadQr();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('登录雨课堂'),
        actions: [
          DropdownButton<RainServer>(
            value: _server,
            underline: const SizedBox.shrink(),
            onChanged: (value) {
              if (value == null || value == _server) return;
              _switchServer(value);
            },
            items: RainServer.values
                .map((e) => DropdownMenuItem(value: e, child: Text(e.label)))
                .toList(),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: const [
              LoginMode.sms,
              LoginMode.password,
              LoginMode.qr,
              LoginMode.cookie,
            ]
                .map(
                  (mode) => ChoiceChip(
                    label: Text(_modeLabel(mode)),
                    avatar: Icon(_modeIcon(mode), size: 18),
                    selected: _mode == mode,
                    onSelected: (_) => _switchMode(mode),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 16),
          switch (_mode) {
            LoginMode.qr => _buildQr(theme),
            LoginMode.cookie => _buildCookie(theme),
            LoginMode.password => _buildPassword(theme),
            LoginMode.sms => _buildSms(theme),
          },
          const SizedBox(height: 16),
          if (_error != null)
            Card(
              color: theme.colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _error!,
                      style: TextStyle(color: theme.colorScheme.onErrorContainer),
                    ),
                    if (_suggestSmsLogin)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: FilledButton.tonalIcon(
                          onPressed: () {
                            final phone = _accountController.text.trim();
                            if (phone.isNotEmpty && !phone.contains('@')) {
                              _phoneController.text = phone;
                            }
                            setState(() {
                              _suggestSmsLogin = false;
                              _error = null;
                            });
                            _switchMode(LoginMode.sms);
                          },
                          icon: const Icon(Icons.sms_outlined),
                          label: const Text('改用短信登录'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _modeLabel(LoginMode mode) => switch (mode) {
        LoginMode.qr => '扫码',
        LoginMode.password => '账号密码',
        LoginMode.sms => '短信验证码',
        LoginMode.cookie => 'Cookie',
      };

  IconData _modeIcon(LoginMode mode) => switch (mode) {
        LoginMode.qr => Icons.qr_code_2,
        LoginMode.password => Icons.password,
        LoginMode.sms => Icons.sms_outlined,
        LoginMode.cookie => Icons.cookie_outlined,
      };

  Widget _buildQr(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: _loadingQr
                    ? const CircularProgressIndicator()
                    : _qrWidget(),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _waiting
                  ? '请用「雨课堂」App 扫码，二维码每 30 秒自动更新'
                  : '正在换一张新二维码…',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: _loadingQr
                      ? null
                      : () {
                          _qrAutoRefreshes = 0;
                          _loadQr();
                        },
                  icon: const Icon(Icons.refresh),
                  label: const Text('刷新二维码'),
                ),
                const SizedBox(width: 12),
                TextButton(
                  onPressed: () => _switchMode(LoginMode.sms),
                  child: const Text('改用短信登录'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '同一台手机：截图后用微信「扫一扫 → 右上角相册」选中这张截图即可识别；'
              '有第二台设备时也可以直接用雨课堂 App 扫。\n'
              '等待扫码期间已临时开启后台保活，切到微信再切回来不会断开。',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  /// 官方文档要求：优先用 qrContent 本地绘码，缺字段时才退回服务端图片。
  Widget _qrWidget() {
    final content = _qr?.content;
    if (content != null && content.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: QrImageView(
          data: content,
          version: QrVersions.auto,
          gapless: true,
          backgroundColor: Colors.white,
          eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Colors.black),
          dataModuleStyle: const QrDataModuleStyle(
            dataModuleShape: QrDataModuleShape.square,
            color: Colors.black,
          ),
        ),
      );
    }
    final imageUrl = _qr?.imageUrl;
    if (imageUrl != null && imageUrl.isNotEmpty) {
      return RemoteImage(imageUrl, fit: BoxFit.contain);
    }
    return const Text('二维码加载失败');
  }

  Widget _buildCookie(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('粘贴浏览器或抓包里 ${_server.host} 的 Cookie', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            TextField(
              controller: _cookieController,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(
                hintText: 'sessionid=...; csrftoken=...',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _submitting ? null : _loginWithCookies,
                icon: _submitting ? _spinner() : const Icon(Icons.login),
                label: const Text('校验并登录'),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '只粘贴 Cookie 本身，缺少字段会校验失败。',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPassword(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _accountController,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '手机号或邮箱',
                helperText: '含 @ 视为邮箱登录，否则按手机号登录',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passwordController,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: '密码', border: OutlineInputBorder()),
            ),
            _captchaRow(theme),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _submitting ? null : _loginWithPassword,
                icon: _submitting ? _spinner() : const Icon(Icons.login),
                label: const Text('登录'),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '密码不会被保存。如果服务端要求人机验证，先完成上面的验证再登录。',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSms(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _phoneController,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(labelText: '手机号', border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: (_sendingCode || _cooldown > 0) ? null : _sendSmsCode,
                  child: _sendingCode
                      ? _spinner()
                      : Text(_cooldown > 0 ? '$_cooldown 秒' : '发送验证码'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _smsCodeController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '短信验证码', border: OutlineInputBorder()),
            ),
            _captchaRow(theme),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _submitting ? null : _loginWithSms,
                icon: _submitting ? _spinner() : const Icon(Icons.login),
                label: const Text('登录'),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '发送验证码需要先完成腾讯人机验证，验证凭证只用于本次登录。',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
          ],
        ),
      ),
    );
  }

  Widget _captchaRow(ThemeData theme) {
    final done = _captcha != null;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(
        children: [
          Icon(done ? Icons.verified : Icons.shield_outlined, size: 18, color: done ? Colors.green : null),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              done ? '已通过人机验证' : '尚未通过人机验证',
              style: theme.textTheme.bodySmall,
            ),
          ),
          TextButton(
            onPressed: _runCaptcha,
            child: Text(done ? '重新验证' : '人机验证'),
          ),
        ],
      ),
    );
  }

  Widget _spinner() => const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2));
}
