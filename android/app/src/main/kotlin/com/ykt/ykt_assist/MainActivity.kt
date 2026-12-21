package com.ykt.ykt_assist

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 诊断通道：把 Dart 侧日志转发到 logcat，release 包也能直接用 adb 看。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ykt/diag")
            .setMethodCallHandler { call, result ->
                if (call.method == "log") {
                    val text = call.argument<String>("text") ?: ""
                    for (line in text.split('\n')) {
                        if (line.isNotBlank()) Log.i("YktApp", line)
                    }
                    result.success(true)
                } else {
                    result.notImplemented()
                }
            }
        // 导出到系统相册 / 下载目录（MediaStore），相册和文件管理器都能看到。
        // saveApk 额外返回 content URI，供安装器使用。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ykt/storage")
            .setMethodCallHandler { call, result ->
                val method = call.method
                if (method == "installApk") {
                    val uri = call.argument<String>("uri")
                    if (uri == null) {
                        result.error("bad_args", "缺少 uri", null)
                        return@setMethodCallHandler
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        !packageManager.canRequestPackageInstalls()
                    ) {
                        try {
                            startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName"),
                                )
                            )
                        } catch (_: Exception) {
                        }
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(Uri.parse(uri), "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("install_failed", e.message ?: "无法启动安装", null)
                    }
                    return@setMethodCallHandler
                }
                if (method != "saveImage" && method != "saveFile" && method != "saveApk") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val bytes = call.argument<ByteArray>("bytes")
                val name = call.argument<String>("name")
                if (bytes == null || name == null) {
                    result.error("bad_args", "缺少 bytes 或 name", null)
                    return@setMethodCallHandler
                }
                val mime = call.argument<String>("mime") ?: if (method == "saveApk") {
                    "application/vnd.android.package-archive"
                } else {
                    "application/octet-stream"
                }
                Thread {
                    try {
                        if (method == "saveApk") {
                            val saved = MediaStoreSaver.saveApk(this, bytes, name, mime)
                            runOnUiThread {
                                result.success(mapOf("path" to saved.path, "uri" to saved.uri))
                            }
                        } else {
                            val path = if (method == "saveImage") {
                                MediaStoreSaver.saveImage(this, bytes, name, mime)
                            } else {
                                MediaStoreSaver.saveFile(this, bytes, name, mime)
                            }
                            runOnUiThread { result.success(path) }
                        }
                    } catch (e: Exception) {
                        Log.w(TAG, "导出到公共目录失败：${e.message}")
                        runOnUiThread { result.error("save_failed", e.message ?: "保存失败", null) }
                    }
                }.start()
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ykt/keepalive")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        Log.i(TAG, "保活：收到 start，通知权限=${hasNotificationPermission()}")
                        requestNotificationPermissionIfNeeded()
                        requestIgnoreBatteryOptimizations()
                        KeepAliveService.start(this)
                        Log.i(TAG, "保活：startService 已调用，isRunning=${KeepAliveService.isRunning}")
                        result.success(true)
                    }
                    "stop" -> {
                        Log.i(TAG, "保活：收到 stop")
                        KeepAliveService.stop(this)
                        result.success(true)
                    }
                    "isRunning" -> result.success(KeepAliveService.isRunning)
                    "hasNotificationPermission" -> result.success(hasNotificationPermission())
                    else -> result.notImplemented()
                }
            }
    }

    /** Android 13+ 必须运行时授权，否则前台服务的通知会被系统丢掉。 */
    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (hasNotificationPermission()) return
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            NOTIFICATION_REQUEST_CODE,
        )
    }

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
    }

    /**
     * 申请"忽略电池优化"：不加白名单的话，Doze 会推迟网络，
     * 前台服务还在、但连接会静默断掉。
     */
    private fun requestIgnoreBatteryOptimizations() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val power = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
        if (power.isIgnoringBatteryOptimizations(packageName)) {
            Log.i(TAG, "电池优化：已豁免")
            return
        }
        try {
            Log.i(TAG, "电池优化：申请豁免")
            startActivity(
                Intent(
                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:$packageName"),
                )
            )
        } catch (e: Exception) {
            // 部分 ROM 没有这个页面，退回应用详情页。
            Log.w(TAG, "电池优化：跳转失败 ${e.message}")
            try {
                startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                )
            } catch (_: Exception) {
            }
        }
    }

    companion object {
        private const val TAG = "YktKeepAlive"
        private const val NOTIFICATION_REQUEST_CODE = 4201
    }
}
