package com.xiaoman.xiaoman

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * Low-priority foreground service that keeps the process alive while automatic
 * bookkeeping is enabled, so the notification listener stays connected on ROMs
 * that aggressively kill background apps (MIUI / HyperOS etc.).
 */
class AutoBookService : Service() {
    companion object {
        const val CHANNEL = "xiaoman_auto_service"
        private const val NOTIFY_ID = 4501

        fun start(ctx: Context) {
            if (!AutoBookPrefs.enabled(ctx)) return
            try {
                val i = Intent(ctx, AutoBookService::class.java)
                if (Build.VERSION.SDK_INT >= 26) ctx.startForegroundService(i) else ctx.startService(i)
            } catch (_: Exception) {
            }
        }

        fun stop(ctx: Context) {
            try {
                ctx.stopService(Intent(ctx, AutoBookService::class.java))
            } catch (_: Exception) {
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
        startForegroundCompat()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!AutoBookPrefs.enabled(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        ensureChannel()
        startForegroundCompat()
        return START_STICKY
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (nm.getNotificationChannel(CHANNEL) != null) return
        val ch = NotificationChannel(CHANNEL, "自动记账后台", NotificationManager.IMPORTANCE_LOW)
        ch.description = "保持自动记账在后台识别支付通知"
        ch.setShowBadge(false)
        nm.createNotificationChannel(ch)
    }

    private fun buildNotification(): Notification {
        val open = Intent(this, MainActivity::class.java).apply {
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            )
        }
        val flags = if (Build.VERSION.SDK_INT >= 23) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pi = PendingIntent.getActivity(this, 4501, open, flags)
        val b = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).apply { setPriority(Notification.PRIORITY_LOW) }
        }
        return b.setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("小满自动记账运行中")
            .setContentText("识别到支付后会在当前屏幕弹出确认卡片")
            .setOngoing(true)
            .setContentIntent(pi)
            .setCategory(Notification.CATEGORY_SERVICE)
            .build()
    }

    private fun startForegroundCompat() {
        val n = buildNotification()
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(NOTIFY_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(NOTIFY_ID, n)
            }
        } catch (_: Exception) {
            stopSelf()
        }
    }
}
