package com.xiaoman.xiaoman

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/**
 * 半屏确认卡片（类似一木记账）：识别到支付后直接盖在当前屏幕上。
 *
 * 展开态是一张卡片；往下拖卡片或点顶部把手可折叠成一条小胶囊，
 * 点小胶囊再展开——方便先看完被挡住的页面再回来记账。
 * 卡片区域之外的事件会直接穿透，不影响当前页面操作。
 */
object AutoBillOverlay {

    private var root: FrameLayout? = null
    private var expanded: LinearLayout? = null
    private var collapsed: LinearLayout? = null
    private var currentBill: Map<String, Any>? = null
    private val handler = Handler(Looper.getMainLooper())
    private var dragDownY = 0f
    private var dragging = false

    private const val AUTO_DISMISS_MS = 90_000L
    private const val COLLAPSE_THRESHOLD_PX = 140f

    fun isShowing(): Boolean = root != null

    fun dismiss(ctx: Context) {
        handler.removeCallbacksAndMessages(null)
        root?.let { r ->
            try {
                (ctx.getSystemService(Context.WINDOW_SERVICE) as? WindowManager)?.removeView(r)
            } catch (_: Exception) {
            }
        }
        root = null
        expanded = null
        collapsed = null
        currentBill = null
        dragging = false
    }

    fun show(ctx: Context): Boolean {
        if (!Settings.canDrawOverlays(ctx)) return false
        val bill = AutoBookPrefs.pending(ctx) ?: return false
        dismiss(ctx)
        currentBill = bill
        val appCtx = ctx.applicationContext
        val screen = appCtx.resources.displayMetrics

        val cardWidth = screen.widthPixels - dp(appCtx, 24f)
        val exp = buildExpanded(appCtx, bill)
        val col = buildCollapsed(appCtx, bill)

        val container = FrameLayout(appCtx)
        container.addView(exp)
        container.addView(col)
        root = container
        expanded = exp
        collapsed = col

        val lp = WindowManager.LayoutParams().apply {
            type = if (Build.VERSION.SDK_INT >= 26) {
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            } else {
                @Suppress("DEPRECATION")
                WindowManager.LayoutParams.TYPE_PHONE
            }
            width = cardWidth
            height = WindowManager.LayoutParams.WRAP_CONTENT
            format = android.graphics.PixelFormat.TRANSLUCENT
            flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            y = dp(appCtx, 40f)
        }
        try {
            (appCtx.getSystemService(Context.WINDOW_SERVICE) as? WindowManager)?.addView(container, lp)
        } catch (_: Exception) {
            root = null
            expanded = null
            collapsed = null
            currentBill = null
            return false
        }
        expand()
        scheduleDismiss(ctx)
        return true
    }

    private fun scheduleDismiss(ctx: Context) {
        handler.removeCallbacksAndMessages(null)
        handler.postDelayed({ dismiss(ctx) }, AUTO_DISMISS_MS)
    }

    private fun expand() {
        expanded?.visibility = View.VISIBLE
        collapsed?.visibility = View.GONE
        root?.translationY = 0f
        dragging = false
    }

    private fun collapse() {
        expanded?.visibility = View.GONE
        collapsed?.visibility = View.VISIBLE
        root?.translationY = 0f
        dragging = false
    }

    private fun dp(ctx: Context, v: Float): Int =
        (v * ctx.resources.displayMetrics.density).toInt()

    // ---------------- expanded card ----------------

    @SuppressLint("ClickableViewAccessibility")
    private fun buildExpanded(ctx: Context, bill: Map<String, Any>): LinearLayout {
        val type = bill["type"] as? String ?: "expense"
        val cents = (bill["amountCents"] as? Number)?.toLong() ?: 0L
        val merchant = bill["merchant"] as? String ?: ""
        val source = bill["source"] as? String ?: ""
        val kind = when (type) {
            "income" -> "收入"
            "transfer" -> "转账"
            else -> "支出"
        }
        val color = when (type) {
            "income" -> Color.rgb(47, 107, 79)
            "transfer" -> Color.rgb(176, 132, 66)
            else -> Color.rgb(192, 57, 43)
        }
        val yuan = String.format("%.2f", cents / 100.0)

        val card = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(ctx, 16f), dp(ctx, 4f), dp(ctx, 16f), dp(ctx, 14f))
            background = GradientDrawable().apply {
                cornerRadius = dp(ctx, 20f).toFloat()
                setColor(Color.WHITE)
                setStroke(dp(ctx, 1f), Color.rgb(232, 237, 231))
            }
        }

        // Drag handle: tap or drag down to collapse.
        val handle = FrameLayout(ctx).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, dp(ctx, 22f)
            )
            isClickable = true
            setOnClickListener { collapse() }
            setOnTouchListener { v, e ->
                when (e.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        dragDownY = e.rawY
                        dragging = false
                        true
                    }
                    MotionEvent.ACTION_MOVE -> {
                        val dy = e.rawY - dragDownY
                        if (dy > 8f || dragging) {
                            dragging = true
                            root?.translationY = dy.coerceAtLeast(0f)
                        }
                        true
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        if (dragging) {
                            if ((root?.translationY ?: 0f) > COLLAPSE_THRESHOLD_PX) collapse() else expand()
                        }
                        dragging = false
                        true
                    }
                    else -> true
                }
            }
        }
        val grabber = View(ctx).apply {
            background = GradientDrawable().apply {
                cornerRadius = dp(ctx, 2f).toFloat()
                setColor(Color.rgb(214, 219, 213))
            }
        }
        handle.addView(
            grabber,
            FrameLayout.LayoutParams(dp(ctx, 40f), dp(ctx, 4f), Gravity.CENTER)
        )
        card.addView(handle)

        // Title row
        val titleRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val title = TextView(ctx).apply {
            text = "识别到一笔$kind"
            textSize = 12f
            setTextColor(Color.rgb(124, 133, 126))
            typeface = Typeface.DEFAULT
        }
        val src = TextView(ctx).apply {
            text = source
            textSize = 12f
            setTextColor(Color.rgb(47, 107, 79))
            setPadding(dp(ctx, 8f), 0, 0, 0)
            typeface = Typeface.DEFAULT_BOLD
        }
        titleRow.addView(title)
        titleRow.addView(src)
        card.addView(titleRow)

        // Amount
        val amount = TextView(ctx).apply {
            text = "¥$yuan"
            textSize = 32f
            setTextColor(color)
            typeface = Typeface.DEFAULT_BOLD
            setPadding(0, dp(ctx, 4f), 0, 0)
        }
        card.addView(amount)

        // Merchant
        val merch = TextView(ctx).apply {
            text = if (merchant.isBlank() || merchant == "未识别商户") "未识别商户" else merchant
            textSize = 14f
            setTextColor(Color.rgb(45, 52, 47))
            typeface = Typeface.DEFAULT
            setPadding(0, dp(ctx, 8f), 0, 0)
        }
        card.addView(merch)

        // Buttons
        val btnRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, dp(ctx, 12f), 0, 0)
        }
        val ignore = overlayButton(
            ctx, "忽略", Color.rgb(242, 244, 241), Color.rgb(72, 80, 74)
        ) {
            AutoBookPrefs.clearPending(ctx)
            dismiss(ctx)
            if (AutoBookPrefs.pending(ctx) != null) show(ctx)
        }
        val record = overlayButton(
            ctx, "记一笔", Color.rgb(47, 107, 79), Color.WHITE
        ) {
            AutoBookPrefs.setDirectRecord(ctx, true)
            dismiss(ctx)
            val i = Intent(ctx, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            try {
                ctx.startActivity(i)
            } catch (_: Exception) {
            }
        }
        val gap = View(ctx).apply { layoutParams = LinearLayout.LayoutParams(dp(ctx, 10f), 0) }
        btnRow.addView(ignore, LinearLayout.LayoutParams(0, dp(ctx, 44f), 1f))
        btnRow.addView(gap)
        btnRow.addView(record, LinearLayout.LayoutParams(0, dp(ctx, 44f), 1f))
        card.addView(btnRow)
        return card
    }

    private fun overlayButton(
        ctx: Context,
        label: String,
        bg: Int,
        fg: Int,
        onClick: () -> Unit
    ): TextView {
        return TextView(ctx).apply {
            text = label
            textSize = 15f
            setTextColor(fg)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            isClickable = true
            background = GradientDrawable().apply {
                cornerRadius = dp(ctx, 14f).toFloat()
                setColor(bg)
            }
            setOnClickListener { onClick() }
        }
    }

    // ---------------- collapsed pill ----------------

    private fun buildCollapsed(ctx: Context, bill: Map<String, Any>): LinearLayout {
        val type = bill["type"] as? String ?: "expense"
        val cents = (bill["amountCents"] as? Number)?.toLong() ?: 0L
        val kind = when (type) {
            "income" -> "收入"
            "transfer" -> "转账"
            else -> "支出"
        }
        val yuan = String.format("%.2f", cents / 100.0)

        val pill = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(ctx, 16f), dp(ctx, 8f), dp(ctx, 8f), dp(ctx, 8f))
            background = GradientDrawable().apply {
                cornerRadius = dp(ctx, 26f).toFloat()
                setColor(Color.argb(242, 255, 255, 255))
                setStroke(dp(ctx, 1f), Color.rgb(222, 230, 222))
            }
            isClickable = true
            setOnClickListener { expand() }
        }
        val label = TextView(ctx).apply {
            text = "小满 · $kind ¥$yuan"
            textSize = 13f
            setTextColor(Color.rgb(45, 52, 47))
            typeface = Typeface.DEFAULT_BOLD
        }
        val open = overlayButton(ctx, "展开", Color.rgb(232, 241, 234), Color.rgb(47, 107, 79)) {
            expand()
        }
        open.setPadding(dp(ctx, 14f), dp(ctx, 6f), dp(ctx, 14f), dp(ctx, 6f))
        pill.addView(label, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        pill.addView(open)
        return pill
    }
}
