package com.xiaoman.xiaoman

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONObject

/** SharedPreferences + pending bill storage for automatic bookkeeping. */
object AutoBookPrefs {
    private const val PREFS = "xiaoman_auto"
    private const val PENDING_PREFS = "xiaoman_auto_pending"
    const val DEFAULT_PACKAGES = "com.tencent.mm,com.eg.android.AlipayGphone,com.unionpay"

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private fun pendingPrefs(ctx: Context) = ctx.getSharedPreferences(PENDING_PREFS, Context.MODE_PRIVATE)

    fun enabled(ctx: Context): Boolean = prefs(ctx).getBoolean("enabled", false)
    fun setEnabled(ctx: Context, value: Boolean) {
        prefs(ctx).edit().putBoolean("enabled", value).apply()
    }

    fun dedupSeconds(ctx: Context): Int = prefs(ctx).getInt("dedup_seconds", 60)
    fun setDedupSeconds(ctx: Context, value: Int) {
        prefs(ctx).edit().putInt("dedup_seconds", value.coerceIn(0, 600)).apply()
    }

    fun packages(ctx: Context): List<String> {
        val raw = prefs(ctx).getString("packages", DEFAULT_PACKAGES) ?: DEFAULT_PACKAGES
        return raw.split(',').map { it.trim() }.filter { it.isNotEmpty() }
    }

    fun setPackages(ctx: Context, list: List<String>) {
        val clean = list.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
        prefs(ctx).edit().putString("packages", clean.joinToString(",")).apply()
    }

    fun listenerEnabled(ctx: Context): Boolean {
        val flat = Settings.Secure.getString(ctx.contentResolver, "enabled_notification_listeners") ?: return false
        val pkg = ctx.packageName
        return flat.split(':').any { it.contains(pkg) }
    }

    fun notificationsEnabled(ctx: Context): Boolean {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return true
        return if (Build.VERSION.SDK_INT >= 24) nm.areNotificationsEnabled() else true
    }

    /** Returns true when this key/time pair may be recorded (dedup window). */
    fun allowDedup(ctx: Context, key: String): Boolean {
        val seconds = dedupSeconds(ctx)
        if (seconds <= 0) return true
        val p = prefs(ctx)
        val lastKey = p.getString("dedup_key", "") ?: ""
        val lastAt = p.getLong("dedup_at", 0L)
        val now = System.currentTimeMillis()
        if (key == lastKey && now - lastAt < seconds * 1000L) return false
        p.edit().putString("dedup_key", key).putLong("dedup_at", now).apply()
        return true
    }

    fun pending(ctx: Context): Map<String, Any>? {
        val raw = pendingPrefs(ctx).getString("bill", null) ?: return null
        return try {
            val o = JSONObject(raw)
            mapOf(
                "type" to o.optString("type", "expense"),
                "amountCents" to o.optLong("amountCents", 0L),
                "merchant" to o.optString("merchant", ""),
                "note" to o.optString("note", ""),
                "source" to o.optString("source", ""),
                "packageName" to o.optString("packageName", ""),
                "timeMs" to o.optLong("timeMs", 0L)
            )
        } catch (_: Exception) {
            null
        }
    }

    fun putPending(ctx: Context, bill: ParsedBill) {
        val o = JSONObject()
        o.put("type", bill.type)
        o.put("amountCents", bill.amountCents)
        o.put("merchant", bill.merchant)
        o.put("note", bill.note)
        o.put("source", bill.source)
        o.put("packageName", bill.packageName)
        o.put("timeMs", System.currentTimeMillis())
        pendingPrefs(ctx).edit().putString("bill", o.toString()).apply()
    }

    fun clearPending(ctx: Context) {
        pendingPrefs(ctx).edit().remove("bill").apply()
    }

    /** 最近一次收到的候选通知，用于设置页排查「为什么没反应」。 */
    fun lastEvent(ctx: Context): Map<String, Any>? {
        val raw = prefs(ctx).getString("last_event", null) ?: return null
        return try {
            val o = JSONObject(raw)
            mapOf(
                "packageName" to o.optString("packageName", ""),
                "title" to o.optString("title", ""),
                "text" to o.optString("text", ""),
                "result" to o.optString("result", ""),
                "timeMs" to o.optLong("timeMs", 0L)
            )
        } catch (_: Exception) {
            null
        }
    }

    fun setLastEvent(ctx: Context, pkg: String, title: String, text: String, result: String) {
        val o = JSONObject()
        o.put("packageName", pkg)
        o.put("title", title.take(60))
        o.put("text", text.take(120))
        o.put("result", result)
        o.put("timeMs", System.currentTimeMillis())
        prefs(ctx).edit().putString("last_event", o.toString()).apply()
    }
}

/** Parses payment notifications into a draft bill. Pure text, no side effects. */
data class ParsedBill(
    val type: String,
    val amountCents: Long,
    val merchant: String,
    val note: String,
    val source: String,
    val packageName: String
)

object PaymentParser {
    private const val MAX_CENTS = 100_000_000L
    private val BLACKLIST = listOf(
        "验证码", "校验码", "动态密码", "动态码", "中奖", "兑奖", "待支付", "待付款",
        "优惠券", "立减", "满减", "红包", "积分", "领取", "活动", "促销", "限时",
        "未支付", "未付款", "取消订单", "退款失败"
    )
    private val AMOUNT_PATTERNS = listOf(
        Regex("人民币\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)"),
        Regex("([0-9][0-9,]*(?:\\.[0-9]{1,2})?)\\s*元"),
        Regex("[¥￥]\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)"),
        Regex("(?i)RMB\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)")
    )
    private val EXPENSE_WORDS = listOf(
        "支付成功", "已支付", "付款成功", "已付款", "消费", "支出", "扣款", "已扣款",
        "转出", "自动扣款", "成功付款", "交易成功", "支出金额", "付款金额"
    )
    private val INCOME_WORDS = listOf(
        "收入", "收款成功", "已收款", "收款到账", "到账", "转入", "存入", "退款成功",
        "已退款", "收到转账", "入账"
    )
    private val MERCHANT_PATTERNS = listOf(
        Regex("(?:商家|商户|收款方|收款人|付款给|交易对方|对方)\\s*[:：]?\\s*([^\\s,，。;；]{1,20})"),
        Regex("(?:向|给)\\s*([^\\s,，。;；]{1,20}?)\\s*(?:付款|转账|支付)"),
        Regex("(?:支付给|付款给)\\s*([^\\s,，。;；]{1,20})")
    )
    private val GENERIC = setOf(
        "微信支付", "支付宝", "云闪付", "支付成功", "付款成功", "交易提醒", "支付凭证",
        "招行", "招商银行", "中国工商银行", "中国农业银行", "账单", "微信", "支付宝通知"
    )

    private val SOURCE_LABELS = linkedMapOf(
        "com.tencent.mm" to "微信",
        "com.eg.android.AlipayGphone" to "支付宝",
        "com.unionpay" to "云闪付",
        "com.icbc" to "工商银行",
        "com.android.bankabc" to "农业银行",
        "cmb.pb" to "招商银行",
        "com.sankuai.meituan" to "美团",
        "cn.gov.pbc.dcep" to "数字人民币"
    )

    fun sourceLabel(pkg: String): String = SOURCE_LABELS[pkg] ?: pkg

    /** Supported packages, in the order shown in settings. */
    fun supportedPackages(): List<String> = SOURCE_LABELS.keys.toList()

    fun parse(
        pkg: String,
        title: String,
        text: String,
        bigText: String,
        subText: String
    ): ParsedBill? {
        val combined = listOf(title, text, bigText, subText)
            .filter { it.isNotBlank() }
            .joinToString(" ")
            .replace(Regex("\\s+"), " ")
            .trim()
        if (combined.length < 4) return null
        if (BLACKLIST.any { combined.contains(it) }) return null

        val source = sourceLabel(pkg)
        // Remove app labels before looking for income/expense words: "微信支付" itself
        // contains "支付", which must not turn an income notice into an expense.
        val body = combined
            .replace("微信支付", " ")
            .replace("支付宝", " ")
            .replace("云闪付", " ")

        val type: String
        if (body.contains("退款") || body.contains("收款成功") || body.contains("已收款") ||
            body.contains("到账") || body.contains("收到转账") || body.contains("已退款")
        ) {
            type = "income"
        } else if (EXPENSE_WORDS.any { body.contains(it) }) {
            type = "expense"
        } else if (INCOME_WORDS.any { body.contains(it) }) {
            type = "income"
        } else {
            return null
        }

        val amount = findAmount(body) ?: return null
        val merchant = findMerchant(combined, title, source)
        val note = if (merchant.isBlank() || merchant == source) source else merchant
        return ParsedBill(
            type = type,
            amountCents = amount,
            merchant = merchant.ifBlank { "未识别商户" },
            note = note,
            source = source,
            packageName = pkg
        )
    }

    private fun findAmount(text: String): Long? {
        for (re in AMOUNT_PATTERNS) {
            val m = re.find(text) ?: continue
            val raw = m.groupValues[1].replace(",", "")
            val value = raw.toDoubleOrNull() ?: continue
            val cents = Math.round(value * 100.0)
            if (cents in 1..MAX_CENTS) return cents
        }
        return null
    }

    private fun findMerchant(combined: String, title: String, source: String): String {
        for (re in MERCHANT_PATTERNS) {
            val m = re.find(combined) ?: continue
            val v = m.groupValues[1].trim()
            if (v.isNotEmpty() && v !in GENERIC) return v
        }
        val t = title.trim()
        if (t.isNotEmpty() && t !in GENERIC && t != source && t.length <= 20) return t
        return ""
    }
}

/** Posts the "found a bill" notification that opens the app's confirm sheet. */
object AutoBillNotifier {
    private const val CHANNEL = "xiaoman_auto_v2"
    private const val LEGACY_CHANNEL = "xiaoman_auto"
    private const val NOTIFY_ID = 4502

    private fun ensureChannel(ctx: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        // 旧通道是普通优先级，不会弹横幅；删掉换成高优先级。
        nm.deleteNotificationChannel(LEGACY_CHANNEL)
        val existing = nm.getNotificationChannel(CHANNEL)
        if (existing != null && existing.importance >= NotificationManager.IMPORTANCE_HIGH) return
        val ch = NotificationChannel(CHANNEL, "自动记账提醒", NotificationManager.IMPORTANCE_HIGH)
        ch.description = "识别到支付通知后提醒确认记账"
        ch.lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        nm.createNotificationChannel(ch)
    }

    fun notify(ctx: Context, bill: ParsedBill) {
        if (!AutoBookPrefs.notificationsEnabled(ctx)) return
        ensureChannel(ctx)
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val intent = Intent(ctx, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val flags = if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE else PendingIntent.FLAG_UPDATE_CURRENT
        val pi = PendingIntent.getActivity(ctx, 4502, intent, flags)
        val yuan = String.format("%.2f", bill.amountCents / 100.0)
        val kind = if (bill.type == "income") "收入" else "支出"
        val title = "发现一笔$kind ¥$yuan"
        val body = if (bill.merchant.isBlank() || bill.merchant == "未识别商户") {
            "${bill.source} · 点击确认记账"
        } else {
            "${bill.merchant} · ${bill.source} · 点击确认记账"
        }
        val n = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(ctx, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(ctx)
        }
        // 自适应图标做通知小图标在部分系统会被判无效导致通知发不出去，这里用系统图标。
        n.setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(title)
            .setContentText(body)
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_EVENT)
            .setContentIntent(pi)
        if (Build.VERSION.SDK_INT < 26) {
            @Suppress("DEPRECATION")
            n.setPriority(Notification.PRIORITY_HIGH)
        }
        try {
            nm.notify(NOTIFY_ID, n.build())
        } catch (_: SecurityException) {
            // Notifications are not allowed; the bill is still stored as pending.
        }
    }
}

/** Listens for payment notifications and turns them into pending draft bills. */
class AutoBillListenerService : NotificationListenerService() {

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        try {
            val ctx = applicationContext
            val pkg = sbn.packageName ?: return
            if (pkg == ctx.packageName) return
            if (!AutoBookPrefs.packages(ctx).contains(pkg)) return
            val n = sbn.notification ?: return
            val extras = n.extras ?: return
            val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
            val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString() ?: ""
            val big = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString() ?: ""
            val sub = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString() ?: ""
            val preview = listOf(title, big.ifBlank { text })
                .filter { it.isNotBlank() }
                .joinToString(" ")
            if (preview.isBlank()) return
            // 大多数聊天通知跟钱无关，先做个便宜的关键词预筛，避免每次通知都写盘。
            val moneyHint = Regex("[¥￥]|元|人民币|RMB|支付|付款|消费|扣款|到账|收款|退款")
            if (!moneyHint.containsMatchIn(preview)) return
            if (!AutoBookPrefs.enabled(ctx)) {
                AutoBookPrefs.setLastEvent(ctx, pkg, title, preview, "跳过：自动记账未开启")
                return
            }
            val bill = PaymentParser.parse(pkg, title, text, big, sub)
            if (bill == null) {
                AutoBookPrefs.setLastEvent(ctx, pkg, title, preview, "未识别为账单")
                return
            }
            val dedupKey = pkg + "|" + bill.type + "|" + bill.amountCents + "|" + bill.merchant
            if (!AutoBookPrefs.allowDedup(ctx, dedupKey)) {
                AutoBookPrefs.setLastEvent(ctx, pkg, title, preview, "重复通知已合并")
                return
            }
            AutoBookPrefs.putPending(ctx, bill)
            val kind = if (bill.type == "income") "收入" else "支出"
            val yuan = String.format("%.2f", bill.amountCents / 100.0)
            AutoBookPrefs.setLastEvent(ctx, pkg, title, preview,
                "已识别：$kind ¥$yuan · ${bill.merchant}")
            AutoBillNotifier.notify(ctx, bill)
        } catch (_: Exception) {
            // Never let a malformed notification crash the listener.
        }
    }
}
