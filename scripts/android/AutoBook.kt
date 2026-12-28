package com.xiaoman.xiaoman

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import org.json.JSONObject
import org.json.JSONArray

/** SharedPreferences + pending bill storage for automatic bookkeeping. */
object AutoBookPrefs {
    private const val PREFS = "xiaoman_auto"
    private const val PENDING_PREFS = "xiaoman_auto_pending"
    const val LEGACY_DEFAULT_PACKAGES = "com.tencent.mm,com.eg.android.AlipayGphone,com.unionpay"
    const val DEFAULT_PACKAGES = "com.tencent.mm,com.eg.android.AlipayGphone"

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

    /** 系统「无障碍 → 已下载的服务」里是否开启了「小满自动记账」。 */
    fun accessibilityEnabled(ctx: Context): Boolean {
        val flat = Settings.Secure.getString(
            ctx.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
        ) ?: return false
        return flat.split(':').any { it.contains("AutoBookAccessibilityService") }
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
        "paymentMethod" to o.optString("paymentMethod", ""),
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
        val arr0 = readQueue(ctx)
        for (i in 0 until arr0.length()) {
            val old = arr0.optJSONObject(i) ?: continue
            val same = if (bill.orderNo.isNotEmpty()) {
                old.optString("orderNo", "") == bill.orderNo
            } else {
                old.optString("packageName", "") == bill.packageName &&
                    old.optString("type", "") == bill.type &&
                    old.optLong("amountCents", 0L) == bill.amountCents &&
                    old.optString("merchant", "") == bill.merchant
            }
            if (same) return
        }
        val o = JSONObject()
        o.put("type", bill.type)
        o.put("amountCents", bill.amountCents)
        o.put("merchant", bill.merchant)
        o.put("note", bill.note)
        o.put("source", bill.source)
        o.put("packageName", bill.packageName)
        o.put("orderNo", bill.orderNo)
        o.put("paymentMethod", bill.paymentMethod)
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
        AutoBillNotifier.cancel(ctx)
    }

    fun clearAllPending(ctx: Context) {
        pendingPrefs(ctx).edit().remove("queue").remove("bill").apply()
        AutoBillNotifier.cancel(ctx)
    }

    fun directRecord(ctx: Context): Boolean = prefs(ctx).getBoolean("direct_record", false)
    fun setDirectRecord(ctx: Context, value: Boolean) {
        prefs(ctx).edit().putBoolean("direct_record", value).apply()
    }

    /** 「测试读屏」请求时间戳；服务看到超过 5 秒后 dump 一次当前窗口。 */
    fun testRequestAt(ctx: Context): Long = prefs(ctx).getLong("test_request_at", 0L)
    fun setTestRequestAt(ctx: Context, value: Long) {
        prefs(ctx).edit().putLong("test_request_at", value).apply()
    }

    /** 最近一次识别到的内容与结果，用于设置页排查「为什么没反应」。 */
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
    val orderNo: String = "",
    val paymentMethod: String = ""
)

/** 记录主界面/记账弹层是否在前台，避免重复弹窗。 */
object AutoBookRuntime {
    @Volatile var mainVisible: Boolean = false
    @Volatile var recordVisible: Boolean = false
    val appVisible: Boolean get() = mainVisible || recordVisible
}

/** 金额/商户/单号的纯文本提取，供无障碍页面解析与通知解析共用。 */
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
    private val TXN_HINTS = listOf(
        "消费", "支付", "付款", "支出", "收入", "收款", "转账", "转入", "转出", "退款",
        "到账", "扣款", "金额", "存入"
    )
    private val BALANCE_HINTS = listOf("余额", "可用额度", "信用额度", "积分", "手续费", "服务费")
    private val MERCHANT_PATTERNS = listOf(
        Regex("(?:付款商家|收款方全称|商户全称|商户名称|商家名称|收款单位|收款商户|商家|商户|收款方|收款人|交易对方|对方户名|对方账户|对方|付款给|转账给|支付给|付款对象)\\s*[:：]?\\s*([^\\s,，。;；:：]{1,40})"),
        Regex("(?:向|给)\\s*([^\\s,，。;；]{1,30}?)\\s*(?:付款|转账|支付)"),
        Regex("在\\s*([^\\s,，。;；]{1,24}?)\\s*(?:消费|付款|支付|交易)"),
        Regex("(?:消费|付款|支付|转账)(?:商户|商家)\\s*[:：]?\\s*([^\\s,，。;；]{1,20})")
    )
    private val PAY_METHOD_LABELS = listOf(
        "付款方式", "支付方式", "付款卡", "支付卡", "付款账户", "支付账户",
        "付款渠道", "支付渠道", "扣款方式", "扣款账户", "支付银行", "银行卡"
    )
    private val PAY_METHOD_PATTERNS = listOf(
        Regex("(?:付款方式|支付方式|付款卡|支付卡|付款账户|支付账户|付款渠道|支付渠道|扣款方式|扣款账户|支付银行|银行卡)\\s*[:：]?\\s*([^\\n,，。;；]{2,30})"),
        Regex("((?:招商银行|工商银行|建设银行|农业银行|中国银行|交通银行|邮储银行|中信银行|民生银行|光大银行|平安银行|浦发银行|广发银行|华夏银行|兴业银行|北京银行|上海银行|宁波银行)[^\\s,，。;；]{0,8}(?:储蓄卡|信用卡|借记卡)?\\s*[（(]?\\d{4}[)）]?)"),
        Regex("(花呗|余额宝|零钱通|零钱|数字人民币|云闪付)")
    )
    private val GENERIC = setOf(
        "微信支付", "支付宝", "云闪付", "支付成功", "付款成功", "交易提醒", "支付凭证",
        "招行", "招商银行", "中国工商银行", "中国农业银行", "中国建设银行", "中国银行",
        "交通银行", "邮储银行", "中信银行", "民生银行", "光大银行", "平安银行", "浦发银行",
        "广发银行", "掌上生活", "美团", "京东", "京东金融", "拼多多", "淘宝", "抖音",
        "数字人民币", "微信", "支付宝通知", "服务通知", "交易通知", "账单"
    )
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

    /** 在整段文字里找金额（分）。 */
    fun amount(text: String): Long? = findAmount(text)

    /** 在整段文字里找商户名；找不到时退回标题，再退回空串。 */
    fun merchant(combined: String, title: String, source: String): String =
        findMerchant(combined, title, source)

    /** 在整段文字里找订单/交易单号。 */
    fun orderNo(text: String): String = findOrderNo(text)

    /** 在整段文字里找支付卡/付款方式（如「余额宝」「招商银行储蓄卡(6264)」）。 */
    fun paymentMethod(text: String): String = findPaymentMethod(text)

    fun isBlacklisted(text: String): Boolean = BLACKLIST.any { text.contains(it) }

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
            if (v.length > 30) v = v.take(30)
            if (v.isNotEmpty() && v !in GENERIC && !v.contains("余额") && !v.contains("尾号")) return v
        }
        val t = title.trim().trim('，', ',', '。', '：', ':')
        if (t.isNotEmpty() && t !in GENERIC && t != source && t.length <= 30 && !t.contains("尾号")) return t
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

    private fun findPaymentMethod(text: String): String {
        for (re in PAY_METHOD_PATTERNS) {
            val m = re.find(text) ?: continue
            var v = m.groupValues[1].trim()
                .trim('，', ',', '。', '.', '：', ':', '；', ';', ' ', '　')
            if (v.length > 24) v = v.take(24)
            if (v.isNotEmpty() && !v.contains("待支付")) return v
        }
        return ""
    }
}

/**
 * 无障碍页面/通知文字解析：识别微信、支付宝的支付结果。
 *
 * 微信在前台付款时往往不发通知（旧版通知监听方案漏单的根因），
 * 所以主通道是读「支付成功」页面上的文字；通知事件作为双保险。
 */
object ScreenParser {
    private val SUCCESS_WORDS = listOf(
        "支付成功", "付款成功", "交易成功", "转账成功", "已转账", "收款成功",
        "已收款", "退款成功", "已退款", "已支付", "支付完成", "付款完成",
        "已收下", "已到账", "收款到账", "扣款成功", "已扣款", "缴费成功",
        "付款完成", "交易完成"
    )
    private val FAIL_WORDS = listOf(
        "支付失败", "付款失败", "交易失败", "未支付", "待支付", "已取消",
        "已撤销", "已关闭", "已过期", "验证码", "余额不足"
    )
    private val INCOME_HINTS = listOf(
        "收款成功", "已收款", "退款成功", "已退款", "已收下", "已到账", "收款到账", "到账"
    )
    private val TRANSFER_HINTS = listOf("转账成功", "已转账", "转账给", "转账金额")
    /**
     * 支付结果页的「结构特征」：只有成功词+金额还可能是消息列表里的旧消息预览，
     * 必须同时出现这些页面组件之一，才认定当前页是支付结果页。
     */
    private val PAGE_MARKERS = listOf(
        "返回商家", "账单详情", "交易详情", "支付凭证", "付款方式", "支付方式",
        "付款卡", "支付卡", "付款账户", "支付账户", "扣款方式", "扣款账户",
        "订单号", "交易单号", "交易号", "流水号", "付款商家", "商户名称",
        "商户全称", "收款方", "收款方全称", "收款人", "交易对方", "当前状态",
        "支付时间", "商品说明", "商品", "收单机构", "商户单号", "完成"
    )
    /** 信息流/消息页面特征：出现这些说明不是支付结果页。 */
    private val FEED_WORDS = listOf("最近消息", "条新消息", "扫一扫", "收付款", "卡包", "为你推荐", "秒杀", "团购")
    /**
     * 解析一屏文字。无论来自通知还是页面，都必须出现「支付成功」类成功词；
     * 这样消息列表、收益提醒、聊天页面里出现金额时不会误弹记账面板。
     */
    fun parse(pkg: String, texts: List<String>, fromNotification: Boolean): ParsedBill? {
        val joined = texts.filter { it.isNotBlank() }.distinct().joinToString("\n")
        if (joined.length < 4) return null
        if (FAIL_WORDS.any { joined.contains(it) }) return null
        val hasSuccess = SUCCESS_WORDS.any { joined.contains(it) }
        if (!hasSuccess) return null
        if (FEED_WORDS.any { joined.contains(it) }) return null
        if (!fromNotification && PAGE_MARKERS.none { joined.contains(it) }) return null
        if (PaymentParser.isBlacklisted(joined)) return null
        val source = PaymentParser.sourceLabel(pkg)
        val type = when {
            INCOME_HINTS.any { joined.contains(it) } -> "income"
            TRANSFER_HINTS.any { joined.contains(it) } -> "transfer"
            else -> "expense"
        }
        val amount = PaymentParser.amount(joined) ?: pageAmount(texts) ?: return null
        var merchant = PaymentParser.merchant(joined, "", source)
        if (merchant.isBlank()) {
            merchant = guessMerchant(texts)
        }
        if (merchant.isBlank()) merchant = "未识别商户"
        val orderNo = PaymentParser.orderNo(joined)
        var paymentMethod = PaymentParser.paymentMethod(joined)
        if (paymentMethod.isBlank()) paymentMethod = guessPaymentMethod(texts)
        val note = if (merchant == "未识别商户") source else merchant
        return ParsedBill(type, amount, merchant, note, source, pkg, orderNo, paymentMethod)
    }

    private val BARE_AMOUNT = Regex("^[+\\-−]?\\s*[¥￥]?\\s*([0-9]{1,3}(?:,[0-9]{3})*|[0-9]+)\\.[0-9]{1,2}$")

    /**
     * 微信/支付宝的「账单详情」页金额只显示裸数字（如「-5.00」「1.00」），
     * 没有任何货币前缀或「元」字，所以单独按整行 token 匹配一次。
     */
    private fun pageAmount(texts: List<String>): Long? {
        for (t in texts) {
            val v = t.trim()
            if (v.isEmpty() || v.length > 14) continue
            val m = BARE_AMOUNT.matchEntire(v) ?: continue
            val raw = m.groupValues[1].replace(",", "")
            val value = raw.toDoubleOrNull() ?: continue
            val cents = Math.round(value * 100.0)
            if (cents in 1..100_000_000L) return cents
        }
        return null
    }

    /** 页面文字把「付款方式」和值拆成上下两个节点时，在这一列里找值。 */
    private fun guessPaymentMethod(texts: List<String>): String {
        val labels = listOf(
            "付款方式", "支付方式", "付款卡", "支付卡", "付款账户", "支付账户",
            "付款渠道", "支付渠道", "扣款方式", "扣款账户", "支付银行", "银行卡"
        )
        val card = Regex(
            "(?:招商银行|工商银行|建设银行|农业银行|中国银行|交通银行|邮储银行|中信银行|民生银行|光大银行|平安银行|浦发银行|广发银行|华夏银行|兴业银行|北京银行|上海银行|宁波银行)[^\\s,，。;；]{0,8}(?:储蓄卡|信用卡|借记卡)?\\s*[（(]?\\d{4}[)）]?"
        )
        for (t in texts) {
            val cardMatch = card.find(t)
            if (cardMatch != null) return cardMatch.value.trim()
        }
        for (i in texts.indices) {
            val raw = texts[i].trim()
            val label = labels.firstOrNull { raw.contains(it) } ?: continue
            val rest = raw.substringAfter(label).trim(' ', '：', ':', '　')
            if (rest.isNotEmpty() && !labels.any { rest == it }) return rest.take(24)
            if (i + 1 < texts.size) {
                val next = texts[i + 1].trim()
                if (next.isNotEmpty() && !labels.any { next.contains(it) }) return next.take(24)
            }
        }
        return ""
    }

    /** 页面文字里没有「商家：」这种明确标记时，猜第一行像商户名的文字。 */
    private fun guessMerchant(texts: List<String>): String {
        val stop = setOf(
            "返回商家", "完成", "确定", "取消", "付款方式", "账单详情", "查看详情",
            "详情", "服务通知", "首页", "我的", "扫一扫", "收付款", "今天", "昨日",
            "通知", "待支付", "支付成功", "付款成功", "交易成功", "转账成功"
        )
        for (t in texts) {
            val v = t.trim().trim('，', ',', '。', '：', ':', '；', ';', ' ', '　')
            if (v.length < 2 || v.length > 20) continue
            if (v in stop) continue
            if (SUCCESS_WORDS.any { v.contains(it) }) continue
            if (FAIL_WORDS.any { v.contains(it) }) continue
            if (v.contains("元") || v.contains("¥") || v.contains("￥")) continue
            if (v.any { it.isDigit() }) continue
            return v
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
        nm.deleteNotificationChannel(LEGACY_CHANNEL)
        val existing = nm.getNotificationChannel(CHANNEL)
        if (existing != null && existing.importance >= NotificationManager.IMPORTANCE_HIGH) return
        val ch = NotificationChannel(CHANNEL, "自动记账提醒", NotificationManager.IMPORTANCE_HIGH)
        ch.description = "识别到支付后提醒确认记账"
        ch.lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        nm.createNotificationChannel(ch)
    }

    fun notify(ctx: Context, bill: ParsedBill) {
        if (!AutoBookPrefs.notificationsEnabled(ctx)) return
        ensureChannel(ctx)
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val intent = Intent(ctx, AutoRecordActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val flags = if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE else PendingIntent.FLAG_UPDATE_CURRENT
        val pi = PendingIntent.getActivity(ctx, 4502, intent, flags)
        val yuan = String.format("%.2f", bill.amountCents / 100.0)
        val kind = when (bill.type) {
            "income" -> "收入"
            "transfer" -> "转账"
            else -> "支出"
        }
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

    fun cancel(ctx: Context) {
        try {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            nm.cancel(NOTIFY_ID)
        } catch (_: Exception) {
        }
    }
}
