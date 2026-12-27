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
import android.content.ComponentName
import org.json.JSONObject
import org.json.JSONArray

/** SharedPreferences + pending bill storage for automatic bookkeeping. */
object AutoBookPrefs {
    private const val PREFS = "xiaoman_auto"
    private const val PENDING_PREFS = "xiaoman_auto_pending"
    const val LEGACY_DEFAULT_PACKAGES = "com.tencent.mm,com.eg.android.AlipayGphone,com.unionpay"
    const val DEFAULT_PACKAGES = "com.tencent.mm,com.eg.android.AlipayGphone,com.unionpay,com.icbc,com.android.bankabc,com.chinamworld.main,com.chinamworld.bocmbci,com.bankcomm.Bankcomm,cmb.pb"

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
        val raw = prefs(ctx).getString("packages", null)
        if (raw == null || raw == LEGACY_DEFAULT_PACKAGES) {
            return DEFAULT_PACKAGES.split(',').map { it.trim() }.filter { it.isNotEmpty() }
        }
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
        val now = System.currentTimeMillis()
        val window = seconds * 1000L
        val raw = p.getString("dedup_history", "[]") ?: "[]"
        val arr = try { JSONArray(raw) } catch (_: Exception) { JSONArray() }
        val kept = JSONArray()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val k = o.optString("k", "")
            val t = o.optLong("t", 0L)
            if (k == key && now - t < window) return false
        }
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val t = o.optLong("t", 0L)
            if (now - t >= window) continue
            kept.put(o)
        }
        val fresh = JSONObject()
        fresh.put("k", key)
        fresh.put("t", now)
        kept.put(fresh)
        while (kept.length() > 24) kept.remove(0)
        p.edit().putString("dedup_history", kept.toString()).apply()
        return true
    }

    private fun billMap(o: JSONObject): Map<String, Any> = mapOf(
        "type" to o.optString("type", "expense"),
        "amountCents" to o.optLong("amountCents", 0L),
        "merchant" to o.optString("merchant", ""),
        "note" to o.optString("note", ""),
        "source" to o.optString("source", ""),
        "packageName" to o.optString("packageName", ""),
        "orderNo" to o.optString("orderNo", ""),
        "timeMs" to o.optLong("timeMs", 0L)
    )

    private fun readQueue(ctx: Context): JSONArray {
        val p = pendingPrefs(ctx)
        val raw = p.getString("queue", null)
        if (raw != null) {
            return try { JSONArray(raw) } catch (_: Exception) { JSONArray() }
        }
        // Migrate the old single-bill storage once.
        val legacy = p.getString("bill", null)
        if (legacy != null) {
            val arr = JSONArray()
            try { arr.put(JSONObject(legacy)) } catch (_: Exception) {}
            p.edit().remove("bill").putString("queue", arr.toString()).apply()
            return arr
        }
        return JSONArray()
    }

    private fun writeQueue(ctx: Context, arr: JSONArray) {
        val p = pendingPrefs(ctx)
        if (arr.length() == 0) p.edit().remove("queue").apply()
        else p.edit().putString("queue", arr.toString()).apply()
    }

    fun pendingCount(ctx: Context): Int = readQueue(ctx).length()

    fun pending(ctx: Context): Map<String, Any>? {
        val arr = readQueue(ctx)
        if (arr.length() == 0) return null
        val o = arr.optJSONObject(0) ?: return null
        return try { billMap(o) } catch (_: Exception) { null }
    }

    fun putPending(ctx: Context, bill: ParsedBill) {
        val o = JSONObject()
        o.put("type", bill.type)
        o.put("amountCents", bill.amountCents)
        o.put("merchant", bill.merchant)
        o.put("note", bill.note)
        o.put("source", bill.source)
        o.put("packageName", bill.packageName)
        o.put("orderNo", bill.orderNo)
        o.put("timeMs", System.currentTimeMillis())
        val arr = readQueue(ctx)
        arr.put(o)
        while (arr.length() > 12) arr.remove(0)
        writeQueue(ctx, arr)
    }

    fun clearPending(ctx: Context) {
        val arr = readQueue(ctx)
        if (arr.length() == 0) return
        arr.remove(0)
        writeQueue(ctx, arr)
    }

    fun clearAllPending(ctx: Context) {
        pendingPrefs(ctx).edit().remove("queue").remove("bill").apply()
    }

    fun directRecord(ctx: Context): Boolean = prefs(ctx).getBoolean("direct_record", false)
    fun setDirectRecord(ctx: Context, value: Boolean) {
        prefs(ctx).edit().putBoolean("direct_record", value).apply()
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
    val packageName: String,
    val orderNo: String = ""
)

object PaymentParser {
    private const val MAX_CENTS = 100_000_000L
    private val BLACKLIST = listOf(
        "验证码", "校验码", "动态密码", "动态码", "中奖", "兑奖", "待支付", "待付款",
        "未支付", "未付款", "取消订单", "退款失败", "退款申请", "退款处理中", "退款中",
        "支付失败", "付款失败", "交易失败", "余额不足", "已取消", "已撤销", "还款成功",
        "账单已出", "提醒还款", "开通", "签约"
    )
    private val AMOUNT_PATTERNS = listOf(
        Regex("人民币\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)"),
        Regex("([0-9][0-9,]*(?:\\.[0-9]{1,2})?)\\s*(?:元|块)"),
        Regex("[¥￥]\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)"),
        Regex("(?i)RMB\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)"),
        Regex("(?i)CNY\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)")
    )
    private val EXPENSE_WORDS = listOf(
        "支付成功", "已支付", "付款成功", "已付款", "消费", "支出", "扣款", "已扣款",
        "转出", "自动扣款", "成功付款", "交易成功", "支出金额", "付款金额", "付款",
        "消费金额", "已消费", "免密支付", "支出人民币"
    )
    private val INCOME_WORDS = listOf(
        "收入", "收款成功", "已收款", "收款到账", "到账", "转入", "存入", "退款成功",
        "已退款", "收到转账", "入账", "收款", "代发工资", "工资收入", "转入金额"
    )
    private val MERCHANT_PATTERNS = listOf(
        Regex("(?:商户全称|商户名称|商家|商户|收款方|收款人|交易对方|对方户名|对方账户|对方|付款给|转账给|支付给)\\s*[:：]?\\s*([^\\s,，。;；:：]{1,24})"),
        Regex("(?:向|给)\\s*([^\\s,，。;；]{1,20}?)\\s*(?:付款|转账|支付)"),
        Regex("在\\s*([^\\s,，。;；]{1,24}?)\\s*(?:消费|付款|支付|交易)"),
        Regex("(?:消费|付款|支付|转账)(?:商户|商家)\\s*[:：]?\\s*([^\\s,，。;；]{1,20})")
    )
    private val GENERIC = setOf(
        "微信支付", "支付宝", "云闪付", "支付成功", "付款成功", "交易提醒", "支付凭证",
        "招行", "招商银行", "中国工商银行", "中国农业银行", "中国建设银行", "中国银行",
        "交通银行", "邮储银行", "中信银行", "民生银行", "光大银行", "平安银行", "浦发银行",
        "广发银行", "掌上生活", "美团", "京东", "京东金融", "拼多多", "淘宝", "抖音",
        "数字人民币", "微信", "支付宝通知", "服务通知", "交易通知", "账单"
    )
    private val TXN_HINTS = listOf(
        "消费", "支付", "付款", "支出", "收入", "收款", "转账", "转入", "转出", "退款",
        "到账", "扣款", "金额", "存入"
    )
    private val BALANCE_HINTS = listOf("余额", "可用额度", "信用额度", "积分", "手续费", "服务费")
    private val ORDER_PATTERNS = listOf(
        Regex("(?:订单号|交易单号|交易号|流水号|凭证号|业务流水号|单号)\\s*[:：]?\\s*([A-Za-z0-9_\\-]{6,40})")
    )

    private val SOURCE_LABELS = linkedMapOf(
        "com.tencent.mm" to "微信",
        "com.eg.android.AlipayGphone" to "支付宝",
        "com.unionpay" to "云闪付",
        "com.icbc" to "工商银行",
        "com.android.bankabc" to "农业银行",
        "com.chinamworld.main" to "建设银行",
        "com.chinamworld.bocmbci" to "中国银行",
        "com.bankcomm.Bankcomm" to "交通银行",
        "cmb.pb" to "招商银行",
        "com.cmbchina.ccd.pluto.cmbActivity" to "掌上生活",
        "com.yitong.mbank.psbc" to "邮储银行",
        "com.citiccard.mobilebank" to "中信银行",
        "com.cmbc.cc.mbank" to "民生银行",
        "com.cebbank.mobile.cemb" to "光大银行",
        "com.pingan.paces.ccms" to "平安银行",
        "com.spdbccc.app" to "浦发银行",
        "com.cgbchina.xpt" to "广发银行",
        "com.sankuai.meituan" to "美团",
        "com.jingdong.app.mall" to "京东",
        "com.jd.jrapp" to "京东金融",
        "com.xunmeng.pinduoduo" to "拼多多",
        "com.taobao.taobao" to "淘宝",
        "com.ss.android.ugc.aweme" to "抖音",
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
    ): ParsedBill? = parseAll(pkg, title, text, bigText, subText, emptyList()).firstOrNull()

    /**
     * Parse one notification. Folded notifications (e.g. 微信支付) may carry
     * several transactions in EXTRA_TEXT_LINES; each line is parsed on its own
     * before falling back to the combined text.
     */
    fun parseAll(
        pkg: String,
        title: String,
        text: String,
        bigText: String,
        subText: String,
        lines: List<String>
    ): List<ParsedBill> {
        val cleanLines = lines.map { it.trim() }.filter { it.length >= 4 }.distinct()
        if (cleanLines.size > 1) {
            val out = LinkedHashMap<String, ParsedBill>()
            for (line in cleanLines) {
                val b = parseCandidate(pkg, line, title) ?: continue
                val k = if (b.orderNo.isNotEmpty()) b.orderNo else b.type + "|" + b.amountCents + "|" + b.merchant
                out.putIfAbsent(k, b)
            }
            if (out.isNotEmpty()) return out.values.toList()
        }
        val combined = (listOf(title, text, bigText, subText) + cleanLines)
            .filter { it.isNotBlank() }
            .joinToString(" ")
            .replace(Regex("\\s+"), " ")
            .trim()
        if (combined.length < 4) return emptyList()
        val bill = parseCandidate(pkg, combined, title) ?: return emptyList()
        return listOf(bill)
    }

    private fun parseCandidate(pkg: String, raw: String, titleFallback: String): ParsedBill? {
        val text = raw.replace(Regex("\\s+"), " ").trim()
        if (text.length < 4) return null
        if (BLACKLIST.any { text.contains(it) }) return null
        val source = sourceLabel(pkg)
        // Remove app labels before looking for income/expense words: "微信支付" itself
        // contains "支付", which must not turn an income notice into an expense.
        val body = text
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
        val merchant = findMerchant(text, titleFallback, source)
        val orderNo = findOrderNo(text)
        val note = if (merchant.isBlank() || merchant == source) source else merchant
        return ParsedBill(
            type = type,
            amountCents = amount,
            merchant = merchant.ifBlank { "未识别商户" },
            note = note,
            source = source,
            packageName = pkg,
            orderNo = orderNo
        )
    }

    private fun findAmount(text: String): Long? {
        val clauses = text.split(Regex("[，,。;；\\n]"))
        var fallback: Long? = null
        for (c in clauses) {
            val t = c.trim()
            if (t.isEmpty()) continue
            val hasTxn = TXN_HINTS.any { t.contains(it) }
            val isBalance = BALANCE_HINTS.any { t.contains(it) }
            if (isBalance && !hasTxn) continue
            val v = findAmountIn(t) ?: continue
            if (hasTxn) return v
            if (!isBalance && fallback == null) fallback = v
        }
        return fallback
    }

    private fun findAmountIn(text: String): Long? {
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
            var v = m.groupValues[1].trim().trim('，', ',', '。', '.', '：', ':', '；', ';')
            if (v.length > 20) v = v.take(20)
            if (v.isNotEmpty() && v !in GENERIC && !v.contains("余额") && !v.contains("尾号")) return v
        }
        val t = title.trim().trim('，', ',', '。', '：', ':')
        if (t.isNotEmpty() && t !in GENERIC && t != source && t.length <= 20 && !t.contains("尾号")) return t
        return ""
    }

    private fun findOrderNo(text: String): String {
        for (re in ORDER_PATTERNS) {
            val m = re.find(text) ?: continue
            val v = m.groupValues[1].trim()
            if (v.length >= 6) return v
        }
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

    override fun onListenerConnected() {
        super.onListenerConnected()
        try {
            AutoBookPrefs.setLastEvent(applicationContext, "", "", "", "通知使用权已连接")
        } catch (_: Exception) {
        }
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        // Some ROMs drop the binding when the app is recycled; ask the system to rebuild it.
        try {
            requestRebind(ComponentName(this, AutoBillListenerService::class.java))
        } catch (_: Exception) {
        }
        try {
            AutoBookPrefs.setLastEvent(applicationContext, "", "", "", "通知使用权断开，已请求重连")
        } catch (_: Exception) {
        }
    }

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
            val lines = mutableListOf<String>()
            val rawLines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            if (rawLines != null) {
                for (l in rawLines) {
                    val s = l?.toString() ?: continue
                    if (s.isNotBlank()) lines.add(s)
                }
            }
            if (big.contains('\n')) lines.addAll(big.split('\n'))
            val preview = (listOf(title, big.ifBlank { text }) + lines)
                .filter { it.isNotBlank() }
                .joinToString(" ")
            if (preview.isBlank()) return
            // 大多数聊天通知跟钱无关，先做个便宜的关键词预筛，避免每次通知都写盘。
            val moneyHint = Regex("[¥￥$]|元|人民币|RMB|CNY|支付|付款|消费|扣款|到账|收款|退款|转账|支出|收入")
            if (!moneyHint.containsMatchIn(preview)) return
            if (!AutoBookPrefs.enabled(ctx)) {
                AutoBookPrefs.setLastEvent(ctx, pkg, title, preview, "跳过：自动记账未开启")
                return
            }
            val bills = PaymentParser.parseAll(pkg, title, text, big, sub, lines)
            if (bills.isEmpty()) {
                AutoBookPrefs.setLastEvent(ctx, pkg, title, preview, "未识别为账单")
                return
            }
            val added = mutableListOf<ParsedBill>()
            for (bill in bills) {
                val dedupKey = if (bill.orderNo.isNotEmpty()) {
                    pkg + "|" + bill.orderNo
                } else {
                    pkg + "|" + bill.type + "|" + bill.amountCents + "|" + bill.merchant
                }
                if (AutoBookPrefs.allowDedup(ctx, dedupKey)) added.add(bill)
            }
            if (added.isEmpty()) {
                AutoBookPrefs.setLastEvent(ctx, pkg, title, preview, "重复通知已合并")
                return
            }
            for (bill in added) AutoBookPrefs.putPending(ctx, bill)
            val first = added.first()
            val kind = if (first.type == "income") "收入" else "支出"
            val yuan = String.format("%.2f", first.amountCents / 100.0)
            val more = if (added.size > 1) " 等${added.size}笔" else ""
            AutoBookPrefs.setLastEvent(ctx, pkg, title, preview,
                "已识别：$kind ¥$yuan · ${first.merchant}$more")
            if (Settings.canDrawOverlays(ctx) && AutoBillOverlay.show(ctx)) {
                // Directly shown over the current screen; skip the extra notification.
            } else {
                AutoBillNotifier.notify(ctx, first)
            }
        } catch (_: Exception) {
            // Never let a malformed notification crash the listener.
        }
    }
}
