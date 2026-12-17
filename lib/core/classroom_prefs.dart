import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';

import 'android_keep_alive.dart';
import 'log.dart';
import 'prefs.dart';

/// 课堂相关偏好：常亮、后台保活、漏题补交。
///
/// 三个都默认保守：常亮开、保活关、补交关。
class ClassroomPrefs {
  ClassroomPrefs._();

  static const _keepScreenOnKey = 'classroom.keep_screen_on';
  static const _keepAliveKey = 'classroom.background_keep_alive';
  static const _autoRetryKey = 'classroom.auto_retry_missed';

  static bool get keepScreenOn => Prefs.getBool(_keepScreenOnKey) ?? true;

  static Future<void> setKeepScreenOn(bool value) => Prefs.setBool(_keepScreenOnKey, value);

  /// 后台保活：iOS 上用"播放静音音频 + UIBackgroundModes audio"维持进程。
  static bool get backgroundKeepAlive => Prefs.getBool(_keepAliveKey) ?? false;

  /// 只有 iOS / Android 实现了保活。
  static bool get keepAliveSupported => Platform.isIOS || Platform.isAndroid;

  static Future<void> setBackgroundKeepAlive(bool value) => Prefs.setBool(_keepAliveKey, value);

  /// 漏题补交：回到课堂时把离开期间开放过、未提交的题用缓存答案补交。
  static bool get autoRetryMissed => Prefs.getBool(_autoRetryKey) ?? false;

  static Future<void> setAutoRetryMissed(bool value) => Prefs.setBool(_autoRetryKey, value);
}

/// 后台保活：iOS 用静音音频，Android 用前台服务。
class BackgroundKeepAlive {
  BackgroundKeepAlive._();

  static final AudioPlayer _player = AudioPlayer();
  static bool _active = false;

  static bool get active => _active;

  static bool supported = false;

  static Future<void> start() async {
    if (_active) return;
    if (Platform.isAndroid) {
      final ok = await AndroidKeepAlive.start();
      _active = ok;
      Log.i(ok ? '后台保活已开启（前台服务）' : '后台保活开启失败（前台服务）');
      return;
    }
    if (!Platform.isIOS) return;
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      await _player.setAsset('assets/silence.wav');
      await _player.setLoopMode(LoopMode.one);
      // 必须是极小的非零音量：iOS 会把 0 音量的播放判成"没在播"，随后挂起进程。
      await _player.setVolume(0.02);
      await _player.play();
      _active = true;
      Log.i('后台保活已开启（音量 0.02，playing=${_player.playing}，asset=silence.wav）');
    } catch (e) {
      Log.w('后台保活开启失败：$e');
      _active = false;
    }
  }

  static Future<void> stop() async {
    if (!_active) return;
    if (Platform.isAndroid) {
      await AndroidKeepAlive.stop();
      _active = false;
      Log.i('后台保活已关闭（前台服务）');
      return;
    }
    try {
      await _player.stop();
    } catch (_) {}
    _active = false;
    Log.i('后台保活已关闭');
  }
}
