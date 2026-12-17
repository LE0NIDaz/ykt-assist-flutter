package com.ykt.ykt_assist

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

/**
 * 前台服务：让 App 切到后台后进程不被系统回收，WebSocket 才能继续收题。
 *
 * 只做「保活」，不执行任何业务逻辑；通知文案故意说明用途，避免误导。
 */
class KeepAliveService : Service() {

    companion object {
        private const val CHANNEL_ID = "ykt_keep_alive"
        private const val NOTIFICATION_ID = 4201

        @Volatile
        var isRunning: Boolean = false
            private set

        fun start(context: Context) {
            val intent = Intent(context, KeepAliveService::class.java)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (_: Throwable) {
                // 系统不允许（例如被限制后台启动）时不要崩，交给 Dart 侧提示
                isRunning = false
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, KeepAliveService::class.java))
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        createChannel()
        val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("雨课堂助手正在保活")
            .setContentText("课堂连接保持中，退出 App 后会自动停止")
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()
        startForeground(NOTIFICATION_ID, notification)
        isRunning = true
        android.util.Log.i("YktKeepAlive", "前台服务已启动，通知已发出")
        // 被系统杀掉后尽量重启
        return START_STICKY
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "课堂保活",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "课堂期间保持连接，减少切后台断线"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    override fun onDestroy() {
        super.onDestroy()
        isRunning = false
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
            // 忽略：某些 ROM 上 stopForeground 可能抛异常
        }
    }
}
