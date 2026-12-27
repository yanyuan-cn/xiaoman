package com.xiaoman.xiaoman

import android.accessibilityservice.AccessibilityService
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * 无障碍服务：读取微信/支付宝当前窗口的支付结果文字，识别金额与商户。
 *
 * 主通道是窗口文字（微信前台付款时不发通知，只能读屏幕）；
 * 通知事件（typeNotificationStateChanged）作为第二通道兜底。
 * 识别到之后优先弹悬浮卡片，没有悬浮窗权限时退回发通知。
 */
class AutoBookAccessibilityService : AccessibilityService() {

    private var lastHash = ""
    private var lastHashAt = 0L
    private val moneyHint = Regex("[¥￥$]|元|人民币|RMB|CNY|支付|付款|消费|扣款|到账|收款|退款|转账|支出|收入")

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        try {
            if (event == null) return
            val ctx = applicationContext
            if (!AutoBookPrefs.enabled(ctx)) return
            val pkg = event.packageName?.toString() ?: return
            if (pkg == ctx.packageName) return
            if (!AutoBookPrefs.packages(ctx).contains(pkg)) return

            val fromNotification =
                event.eventType == AccessibilityEvent.TYPE_NOTIFICATION_STATE_CHANGED
            val texts: List<String> = if (fromNotification) {
                event.text?.mapNotNull { it?.toString() }?.filter { it.isNotBlank() } ?: emptyList()
            } else {
                collectTexts()
            }
            if (texts.isEmpty()) return
            val preview = texts.joinToString(" ")
            // 大多数页面与钱无关，先做便宜的关键词预筛，避免每个页面都去解析。
            if (!moneyHint.containsMatchIn(preview)) return

            // 同一屏会连发多次事件，3 秒内同样内容只处理一次。
            val hash = texts.joinToString("|")
            val now = System.currentTimeMillis()
            if (hash == lastHash && now - lastHashAt < 3000) return
            lastHash = hash
            lastHashAt = now

            val bill = ScreenParser.parse(pkg, texts, fromNotification)
            if (bill == null) {
                if (fromNotification) {
                    AutoBookPrefs.setLastEvent(ctx, pkg, "", preview.take(120), "未识别为账单")
                }
                return
            }
            val dedupKey = if (bill.orderNo.isNotEmpty()) {
                "$pkg|${bill.orderNo}"
            } else {
                "$pkg|${bill.type}|${bill.amountCents}|${bill.merchant}"
            }
            if (!AutoBookPrefs.allowDedup(ctx, dedupKey)) return
            AutoBookPrefs.putPending(ctx, bill)
            val kind = when (bill.type) {
                "income" -> "收入"
                "transfer" -> "转账"
                else -> "支出"
            }
            val yuan = String.format("%.2f", bill.amountCents / 100.0)
            AutoBookPrefs.setLastEvent(ctx, pkg, "", preview.take(120), "已识别：$kind ¥$yuan · ${bill.merchant}")
            if (Settings.canDrawOverlays(ctx) && AutoBillOverlay.show(ctx)) {
                // 卡片已直接显示在当前屏幕上，不再发通知。
            } else {
                AutoBillNotifier.notify(ctx, bill)
            }
        } catch (_: Exception) {
            // 任何异常都不允许拖垮无障碍服务。
        }
    }

    private fun collectTexts(): List<String> {
        val root = rootInActiveWindow ?: return emptyList()
        val out = ArrayList<String>()
        collect(root, out, 0)
        return out
    }

    private fun collect(node: AccessibilityNodeInfo, out: MutableList<String>, depth: Int) {
        if (depth > 40 || out.size > 300) return
        val t = node.text?.toString()
        if (!t.isNullOrBlank()) out.add(t)
        for (i in 0 until node.childCount) {
            val c = node.getChild(i) ?: continue
            collect(c, out, depth + 1)
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        try {
            AutoBookPrefs.setLastEvent(applicationContext, "", "", "", "无障碍服务已连接")
        } catch (_: Exception) {
        }
    }

    override fun onInterrupt() {
    }
}
