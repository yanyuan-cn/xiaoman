package com.xiaoman.xiaoman

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Two native bridges:
 *  - "xiaoman/icon"      launcher icon switch (two activity-alias entries)
 *  - "xiaoman/reminder"  daily reminder (AlarmManager + NotificationManager)
 *  - "xiaoman/media"     delete a gallery image picked through SAF
 *  - "xiaoman/auto"      automatic bookkeeping from payment notifications
 */
class MainActivity : FlutterActivity() {

    private val iconChannel = "xiaoman/icon"
    private val reminderChannel = "xiaoman/reminder"
    private val mediaChannel = "xiaoman/media"
    private val autoChannel = "xiaoman/auto"
    private val reqNotifications = 4201

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, iconChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "get" -> result.success(currentIcon())
                    "set" -> {
                        val id = call.argument<String>("id") ?: "d1"
                        applyIcon(id)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, reminderChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "get" -> result.success(
                        mapOf(
                            "enabled" to Reminder.isEnabled(this),
                            "hour" to Reminder.hour(this),
                            "minute" to Reminder.minute(this)
                        )
                    )
                    "set" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        val hour = call.argument<Int>("hour") ?: 21
                        val minute = call.argument<Int>("minute") ?: 0
                        Reminder.set(this, enabled, hour, minute)
                        result.success(true)
                    }
                    "notificationsEnabled" -> result.success(Reminder.notificationsEnabled(this))
                    "requestNotifications" -> {
                        if (Build.VERSION.SDK_INT >= 33) {
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), reqNotifications)
                        }
                        result.success(true)
                    }
                    "canExactAlarm" -> result.success(Reminder.canExactAlarm(this))
                    "openExactAlarmSettings" -> {
                        Reminder.openExactAlarmSettings(this)
                        result.success(true)
                    }
                    "test" -> {
                        Reminder.notifyNow(this)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        // 开机/更新后把闹钟补上（应用被打开时也补一次，双保险）
        Reminder.scheduleNext(this)
        // 自动记账开启时，顺手把后台常驻服务拉起来（若已有通知使用权）
        if (AutoBookPrefs.enabled(this) && AutoBookPrefs.listenerEnabled(this)) {
            AutoBookService.start(this)
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, mediaChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "deleteImage" -> {
                        val uri = call.argument<String>("uri")
                        if (uri.isNullOrEmpty()) {
                            result.success(false)
                        } else {
                            Gallery.delete(this, uri) { ok -> result.success(ok) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, autoChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getStatus" -> {
                        result.success(
                            mapOf(
                                "enabled" to AutoBookPrefs.enabled(this),
                                "listenerEnabled" to AutoBookPrefs.listenerEnabled(this),
                                "notificationsEnabled" to AutoBookPrefs.notificationsEnabled(this),
                                "dedupSeconds" to AutoBookPrefs.dedupSeconds(this),
                                "packages" to AutoBookPrefs.packages(this),
                                "pending" to AutoBookPrefs.pending(this),
                                "lastEvent" to AutoBookPrefs.lastEvent(this),
                                "overlayAllowed" to Settings.canDrawOverlays(this),
                                "overlayVisible" to AutoBillOverlay.isShowing(),
                                "directRecord" to AutoBookPrefs.directRecord(this)
                            )
                        )
                    }
                    "setEnabled" -> {
                        val on = call.argument<Boolean>("enabled") ?: false
                        AutoBookPrefs.setEnabled(this, on)
                        if (on) {
                            AutoBookService.start(this)
                        } else {
                            AutoBookService.stop(this)
                            AutoBillOverlay.dismiss(this)
                            AutoBookPrefs.clearAllPending(this)
                        }
                        result.success(true)
                    }
                    "setDedup" -> {
                        AutoBookPrefs.setDedupSeconds(this, call.argument<Int>("seconds") ?: 60)
                        result.success(true)
                    }
                    "setPackages" -> {
                        AutoBookPrefs.setPackages(this, call.argument<List<String>>("packages") ?: emptyList())
                        result.success(true)
                    }
                    "openListenerSettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        } catch (_: Exception) {
                        }
                        result.success(true)
                    }
                    "openAppNotificationSettings" -> {
                        try {
                            val i = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            i.putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            startActivity(i)
                        } catch (_: Exception) {
                            try {
                                startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                            } catch (_: Exception) {
                            }
                        }
                        result.success(true)
                    }
                    "requestNotifications" -> {
                        if (Build.VERSION.SDK_INT >= 33) {
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), reqNotifications)
                        }
                        result.success(true)
                    }
                    "clearPending" -> {
                        AutoBookPrefs.clearPending(this)
                        result.success(true)
                    }
                    "openOverlaySettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= 23) {
                                val i = Intent(
                                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                    Uri.parse("package:$packageName")
                                )
                                startActivity(i)
                            }
                        } catch (_: Exception) {
                        }
                        result.success(true)
                    }
                    "ensureService" -> {
                        if (AutoBookPrefs.enabled(this) && AutoBookPrefs.listenerEnabled(this)) {
                            AutoBookService.start(this)
                        }
                        result.success(true)
                    }
                    "clearDirectRecord" -> {
                        AutoBookPrefs.setDirectRecord(this, false)
                        result.success(true)
                    }
                    "dismissOverlay" -> {
                        AutoBillOverlay.dismiss(this)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        Gallery.onActivityResult(requestCode, resultCode)
    }

    // ---------------- launcher icon ----------------

    private fun prefs() =
        getSharedPreferences("xiaoman_icon", Context.MODE_PRIVATE)

    private fun currentIcon(): String = prefs().getString("icon", "d1") ?: "d1"

    private fun applyIcon(id: String) {
        val pm = packageManager
        val d1 = ComponentName(this, "$packageName.LauncherD1")
        val d3 = ComponentName(this, "$packageName.LauncherD3")
        val target = if (id == "d3") d3 else d1
        val other = if (id == "d3") d1 else d3

        // Enable the target before disabling the other, so the launcher never
        // ends up with zero entries.
        pm.setComponentEnabledSetting(
            target,
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
            PackageManager.DONT_KILL_APP
        )
        pm.setComponentEnabledSetting(
            other,
            PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
            PackageManager.DONT_KILL_APP
        )
        prefs().edit().putString("icon", id).apply()
    }
}
