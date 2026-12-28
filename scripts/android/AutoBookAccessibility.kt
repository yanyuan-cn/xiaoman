package com.xiaoman.xiaoman

import android.accessibilityservice.AccessibilityService
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * 无障碍服务：读取微信/支付宝支付结果页面文字，识别金额与商户，
 * 识别成功后写入待确认账单并弹出悬浮卡片（或发通知）。
 *
 * 诊断：所有被过滤的情况都会写入 lastEvent（带原因），设置页「最近识别」
 * 里可以直接看到到底哪一步没通过，方便排查。
 *
 * 「测试读屏」：设置页点击后写 test_request_at 时间戳，服务每 800ms 检查一次，
 * 超过 5 秒后 dump 一次当前窗口的全部文字到 lastEvent（结果以「测试读屏」开头）。
 */
class AutoBookAccessibilityService : AccessibilityService() {

    private var lastHash = ""
    private var lastHashAt = 0L
    private var lastWatchedPkg = ""
    private var lastDiagAt = 0L
    private val moneyHint = Regex("[¥￥$]|元|人民币|RMB|CNY|支付|付款|消费|扣款|到账|收款|退款|转账|支出|收入")
    private val handler = Handler(Looper.getMainLooper())
    private val ticker = object : Runnable {
        override fun run() {
            try {
                val ctx = applicationContext
                val at = AutoBookPrefs.testRequestAt(ctx)
                if (at > 0 && System.currentTimeMillis() - at >= TEST_DELAY_MS) {
                    AutoBookPrefs.setTestRequestAt(ctx, 0L)
                    dumpWindow(ctx)
                }
            } catch (_: Exception) {
            }
            handler.postDelayed(this, 800)
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        try {
            if (event == null) return
            val ctx = applicationContext
            if (!AutoBookPrefs.enabled(ctx)) return
            val pkg = event.packageName?.toString().orEmpty()
            val fromNotification = event.eventType == AccessibilityEvent.TYPE_NOTIFICATION_STATE_CHANGED
            if (pkg.isEmpty()) {
                diag(ctx, "", "事件缺少包名", "type=${event.eventType}", "收到事件但没有包名，已忽略")
                return
            }
            if (pkg == ctx.packageName) return
            val watched = AutoBookPrefs.packages(ctx)
            if (!watched.contains(pkg)) {
                // 离开当前正在看的支付页面（切到桌面/别的应用）时清掉同屏去重，
                // 这样用户手动重新点开同一张支付详情页也能再次弹出确认面板。
                if (!fromNotification &&
                    event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED &&
                    pkg != lastWatchedPkg
                ) {
                    lastHash = ""
                    lastHashAt = 0L
                    lastWatchedPkg = ""
                }
                val label = PaymentParser.sourceLabel(pkg)
                if (label != pkg) {
                    diag(ctx, pkg, "识别来源未勾选", label, "事件已忽略：${label} 不在识别来源里")
                }
                return
            }
            val texts: List<String> = if (fromNotification) {
                event.text?.mapNotNull { it?.toString() }?.filter { it.isNotBlank() } ?: emptyList()
            } else {
                collectTexts(event)
            }
            if (texts.isEmpty()) {
                diag(ctx, pkg, "窗口没有可读文字", "type=${event.eventType}", "收到窗口事件但没读到文字（页面没有把内容暴露给无障碍）")
                return
            }
            val preview = texts.joinToString(" ")
            if (!moneyHint.containsMatchIn(preview)) return
            val hash = texts.joinToString("|")
            val now = System.currentTimeMillis()
            if (hash == lastHash && now - lastHashAt < 3000) return
            lastHash = hash
            lastHashAt = now
            lastWatchedPkg = pkg
            val bill = ScreenParser.parse(pkg, texts, fromNotification)
            if (bill == null) {
                diag(ctx, pkg, preview.take(120), "页面有金额但没匹配上规则", "未识别为账单")
                return
            }
            val dedupKey = if (bill.orderNo.isNotEmpty()) "$pkg|${bill.orderNo}" else "$pkg|${bill.type}|${bill.amountCents}"
            // 通知事件做时间窗口去重；读屏事件只靠上面的 3 秒同屏去重，
            // 用户手动重新点开支付详情页时要能再次弹出确认面板。
            if (fromNotification && !AutoBookPrefs.allowDedup(ctx, dedupKey)) return
            AutoBookPrefs.putPending(ctx, bill)
            val kind = when (bill.type) { "income" -> "收入"; "transfer" -> "转账"; else -> "支出" }
            val yuan = String.format("%.2f", bill.amountCents / 100.0)
            AutoBookPrefs.setLastEvent(ctx, pkg, "", preview.take(120), "已识别：$kind ¥$yuan · ${bill.merchant}")
            // 小满自己在前台时由 Flutter 的记账弹层直接取走 pending；
            // 在别的应用里识别到时，直接用透明 FlutterActivity 弹完整的记账面板。
            if (AutoBookRuntime.appVisible) return
            if (Settings.canDrawOverlays(ctx) && AutoRecordActivity.start(ctx)) return
            AutoBillNotifier.notify(ctx, bill)
        } catch (_: Exception) {
        }
    }

    /** 诊断记录，全局 3 秒节流，避免频繁写 SharedPreferences。 */
    private fun diag(ctx: android.content.Context, pkg: String, title: String, text: String, result: String) {
        val now = System.currentTimeMillis()
        if (now - lastDiagAt < 3000) return
        lastDiagAt = now
        AutoBookPrefs.setLastEvent(ctx, pkg, title.take(60), text.take(120), result)
    }

    /** 收集当前窗口文字：事件自带文字 + 节点 text + 节点 contentDescription。 */
    private fun collectTexts(event: AccessibilityEvent?): List<String> {
        val out = LinkedHashSet<String>()
        event?.text?.mapNotNull { it?.toString() }?.forEach { if (it.isNotBlank()) out.add(it) }
        val root = rootInActiveWindow
        if (root != null) collect(root, out, 0)
        return out.toList()
    }

    private fun collect(node: AccessibilityNodeInfo, out: LinkedHashSet<String>, depth: Int) {
        if (depth > 40 || out.size > 300) return
        node.text?.toString()?.let { if (it.isNotBlank()) out.add(it) }
        node.contentDescription?.toString()?.let { if (it.isNotBlank()) out.add(it) }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            collect(child, out, depth + 1)
        }
    }

    /** 「测试读屏」执行体：dump 当前窗口文字，无论属于哪个应用。 */
    private fun dumpWindow(ctx: android.content.Context) {
        val root = rootInActiveWindow
        if (root == null) {
            AutoBookPrefs.setLastEvent(ctx, "测试读屏", "", "", "测试读屏：当前读不到任何窗口")
            return
        }
        val pkg = root.packageName?.toString().orEmpty()
        val label = PaymentParser.sourceLabel(pkg)
        val out = LinkedHashSet<String>()
        collect(root, out, 0)
        if (out.isEmpty()) {
            AutoBookPrefs.setLastEvent(ctx, "测试读屏", label, "", "测试读屏：这个页面没有把文字暴露给无障碍")
        } else {
            AutoBookPrefs.setLastEvent(
                ctx, "测试读屏", label,
                out.take(14).joinToString(" · ").take(120),
                "测试读屏：读到 ${out.size} 段文字"
            )
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        try {
            AutoBookPrefs.setLastEvent(applicationContext, "", "", "", "无障碍服务已连接")
        } catch (_: Exception) {
        }
        handler.post(ticker)
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    override fun onInterrupt() {
    }

    companion object {
        private const val TEST_DELAY_MS = 5000L
    }
}
