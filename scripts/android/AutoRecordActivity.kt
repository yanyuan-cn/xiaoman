package com.xiaoman.xiaoman

import android.os.Bundle
import android.content.Context
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 透明 Activity：在别的应用（微信/支付宝）上方直接弹出完整的记账面板。
 *
 * 使用独立的 Flutter engine 和入口 `autoRecordMain`，不把主应用窗口切到前台，
 * 保存后直接关闭，回到原来的支付页面。
 */
class AutoRecordActivity : FlutterActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AutoBillOverlay.dismiss(this)
    }

    override fun getDartEntrypointFunctionName(): String = "autoRecordMain"

    override fun getBackgroundMode(): FlutterActivityLaunchConfigs.BackgroundMode =
        FlutterActivityLaunchConfigs.BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 这个轻量 engine 只需要读 pending / 清 pending。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xiaoman/auto")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getStatus" -> {
                        result.success(
                            mapOf(
                                "enabled" to AutoBookPrefs.enabled(this),
                                "accessibilityEnabled" to AutoBookPrefs.accessibilityEnabled(this),
                                "notificationsEnabled" to AutoBookPrefs.notificationsEnabled(this),
                                "dedupSeconds" to AutoBookPrefs.dedupSeconds(this),
                                "packages" to AutoBookPrefs.packages(this),
                                "pending" to AutoBookPrefs.pending(this),
                                "lastEvent" to AutoBookPrefs.lastEvent(this),
                                "overlayAllowed" to android.provider.Settings.canDrawOverlays(this)
                            )
                        )
                    }
                    "clearAllPending" -> {
                        AutoBookPrefs.clearAllPending(this)
                        result.success(true)
                    }
                    "clearPending" -> {
                        AutoBookPrefs.clearPending(this)
                        result.success(true)
                    }
                    "collapseToPill" -> {
                        AutoBillOverlay.show(this)
                        result.success(AutoBillOverlay.isShowing())
                    }
                    "closeRecord" -> {
                        result.success(true)
                        finish()
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onResume() {
        super.onResume()
        AutoBookRuntime.recordVisible = true
    }

    override fun onPause() {
        AutoBookRuntime.recordVisible = false
        super.onPause()
    }

    companion object {
        fun start(ctx: Context): Boolean {
            return try {
                val intent = Intent(ctx, AutoRecordActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_NO_ANIMATION
                }
                ctx.startActivity(intent)
                true
            } catch (_: Exception) {
                false
            }
        }
    }
}
