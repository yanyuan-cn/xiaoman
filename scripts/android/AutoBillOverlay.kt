package com.xiaoman.xiaoman

import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView

/**
 * 记账面板收起后留在屏幕底部的「小胶囊」：不遮挡页面，点一下重新展开完整的记账面板。
 * 点右侧「忽略」丢弃这条待确认账单。
 */
object AutoBillOverlay {
    private var view: View? = null

    fun isShowing(): Boolean = view != null

    fun dismiss(ctx: Context) {
        val v = view ?: return
        view = null
        try {
            val wm = ctx.applicationContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            wm.removeView(v)
        } catch (_: Exception) {
        }
    }

    fun show(ctx: Context) {
        val app = ctx.applicationContext
        if (view != null) return
        if (Build.VERSION.SDK_INT >= 23 && !Settings.canDrawOverlays(app)) return
        val pending = AutoBookPrefs.pending(app) ?: return
        val density = app.resources.displayMetrics.density
        val night = (app.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        val cardColor = if (night) Color.parseColor("#1F2B24") else Color.parseColor("#FFFFFF")
        val ink = if (night) Color.parseColor("#EDF1EE") else Color.parseColor("#1F2A24")
        val ink2 = if (night) Color.parseColor("#A9B7AF") else Color.parseColor("#6B7A72")
        val green = if (night) Color.parseColor("#6FB78F") else Color.parseColor("#2F6B4F")

        fun dp(v: Int): Int = (v * density).toInt()
        fun dpf(v: Float): Float = v * density

        val type = pending["type"] as? String ?: "expense"
        val amountCents = (pending["amountCents"] as? Number)?.toLong() ?: 0L
        val merchant = (pending["merchant"] as? String).orEmpty()
        val source = (pending["source"] as? String).orEmpty()
        val kind = when (type) {
            "income" -> "收入"
            "transfer" -> "转账"
            else -> "支出"
        }
        val kindColor = when (type) {
            "income" -> Color.parseColor("#2E8B57")
            "transfer" -> Color.parseColor("#B08442")
            else -> Color.parseColor("#C9563F")
        }
        val yuan = String.format("%.2f", amountCents / 100.0)

        val root = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(10), dp(10), dp(10))
            background = GradientDrawable().apply {
                setColor(cardColor)
                cornerRadius = dpf(22f)
                setStroke(dp(1), if (night) Color.parseColor("#2F3F36") else Color.parseColor("#E5EAE5"))
            }
            elevation = dpf(6f)
        }

        val badge = TextView(app).apply {
            text = kind.substring(0, 1)
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                setColor(kindColor)
                cornerRadius = dpf(14f)
            }
            layoutParams = LinearLayout.LayoutParams(dp(28), dp(28))
        }
        root.addView(badge)

        val texts = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
                .apply { marginStart = dp(10) }
        }
        val title = TextView(app).apply {
            text = "待确认$kind ¥$yuan"
            setTextColor(ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
        }
        val sub = TextView(app).apply {
            val tail = if (merchant.isNotBlank() && merchant != "未识别商户") "$merchant · " else ""
            text = "${tail}${source.ifEmpty { "自动记账" }} · 点一下展开记账"
            setTextColor(ink2)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
        }
        texts.addView(title)
        texts.addView(sub)
        root.addView(texts)

        val ignore = TextView(app).apply {
            text = "忽略"
            setTextColor(ink2)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(6), dp(8), dp(6))
            setOnClickListener {
                AutoBookPrefs.clearPending(app)
                dismiss(app)
            }
        }
        root.addView(ignore)

        val wm = app.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val screenW = app.resources.displayMetrics.widthPixels
        val params = WindowManager.LayoutParams(
            screenW - dp(24),
            WindowManager.LayoutParams.WRAP_CONTENT,
            if (Build.VERSION.SDK_INT >= 26)
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            else
                @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            y = dp(36)
        }

        fun expand() {
            dismiss(app)
            AutoRecordActivity.start(app)
        }

        root.setOnClickListener { expand() }
        // 轻轻往上一划也能展开
        root.setOnTouchListener { _, ev ->
            if (ev.action == MotionEvent.ACTION_UP) {
                if (ev.y < 0) expand()
            }
            false
        }

        try {
            wm.addView(root, params)
            view = root
        } catch (_: Exception) {
            view = null
        }
    }
}
