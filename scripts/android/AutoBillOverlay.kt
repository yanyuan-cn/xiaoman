package com.xiaoman.xiaoman

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView

/**
 * Floating confirmation card shown over the current screen as soon as a payment
 * notification is parsed (one-tap "记一笔" / "忽略"). Uses the "display over other
 * apps" permission, so it works even when 小满 is in the background.
 */
object AutoBillOverlay {
    private var root: View? = null
    private val handler = Handler(Looper.getMainLooper())
    private var pendingDismiss: Runnable? = null
    private const val DISMISS_DELAY_MS = 30_000L

    fun isShowing(): Boolean = root != null

    private fun dp(ctx: Context, v: Int): Int =
        (v * ctx.resources.displayMetrics.density + 0.5f).toInt()

    fun show(ctx: Context): Boolean {
        if (Build.VERSION.SDK_INT >= 23 && !Settings.canDrawOverlays(ctx)) return false
        if (root != null) return true
        val bill = AutoBookPrefs.pending(ctx) ?: return false
        val app = ctx.applicationContext
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return false
        val income = bill["type"] == "income"
        val amount = (bill["amountCents"] as? Number)?.toLong() ?: 0L
        val merchant = bill["merchant"] as? String ?: ""
        val source = bill["source"] as? String ?: "通知"
        val note = bill["note"] as? String ?: ""
        val yuan = String.format("%.2f", amount / 100.0)
        val accent = Color.parseColor(if (income) "#2F6B4F" else "#C0392B")
        val ink = Color.parseColor("#12211A")
        val ink2 = Color.parseColor("#5B6B62")
        val ink3 = Color.parseColor("#9AA8A0")

        val card = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(app, 18), dp(app, 14), dp(app, 18), dp(app, 14))
            background = GradientDrawable().apply {
                setColor(Color.WHITE)
                cornerRadius = dp(app, 20).toFloat()
                setStroke(dp(app, 1), Color.parseColor("#E8EDE7"))
            }
            elevation = dp(app, 12).toFloat()
            isClickable = true
        }

        val header = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(TextView(app).apply {
            text = "自动记账 · $source"
            setTextColor(ink3)
            textSize = 11.5f
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        })
        header.addView(TextView(app).apply {
            text = "识别到一笔${if (income) "收入" else "支出"}"
            setTextColor(ink2)
            textSize = 11.5f
        })
        card.addView(header)

        card.addView(TextView(app).apply {
            text = (if (income) "+" else "-") + "¥" + yuan
            setTextColor(accent)
            textSize = 27f
            typeface = Typeface.DEFAULT_BOLD
            setPadding(0, dp(app, 4), 0, 0)
        })

        val merchantLabel =
            if (merchant.isBlank() || merchant == "未识别商户") "未识别商户" else merchant
        card.addView(TextView(app).apply {
            text = merchantLabel
            setTextColor(ink)
            textSize = 14.5f
            setPadding(0, dp(app, 2), 0, 0)
        })
        if (note.isNotBlank() && note != source && note != merchant) {
            card.addView(TextView(app).apply {
                text = "备注：$note"
                setTextColor(ink2)
                textSize = 12f
                setPadding(0, dp(app, 4), 0, 0)
            })
        }

        val buttonRow = LinearLayout(app).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(app, 12), 0, 0)
        }
        val ignore = TextView(app).apply {
            text = "忽略"
            textSize = 14.5f
            setTextColor(ink2)
            gravity = Gravity.CENTER
            setPadding(dp(app, 18), dp(app, 11), dp(app, 18), dp(app, 11))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F4F6F2"))
                cornerRadius = dp(app, 12).toFloat()
            }
            setOnClickListener {
                AutoBookPrefs.clearPending(app)
                dismiss(app)
                if (AutoBookPrefs.pending(app) != null) show(app)
            }
        }
        val record = TextView(app).apply {
            text = "记一笔"
            textSize = 14.5f
            setTypeface(Typeface.DEFAULT_BOLD)
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            setPadding(dp(app, 26), dp(app, 11), dp(app, 26), dp(app, 11))
            background = GradientDrawable().apply {
                setColor(accent)
                cornerRadius = dp(app, 12).toFloat()
            }
            setOnClickListener {
                AutoBookPrefs.setDirectRecord(app, true)
                dismiss(app)
                try {
                    val i = Intent(app, MainActivity::class.java).apply {
                        addFlags(
                            Intent.FLAG_ACTIVITY_NEW_TASK or
                                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                                Intent.FLAG_ACTIVITY_CLEAR_TOP
                        )
                    }
                    app.startActivity(i)
                } catch (_: Exception) {
                }
            }
        }
        buttonRow.addView(
            ignore,
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        )
        buttonRow.addView(
            record,
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1.2f).apply {
                leftMargin = dp(app, 10)
            }
        )
        card.addView(buttonRow)

        val wrapper = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(app, 12), 0, dp(app, 12), 0)
            addView(
                card,
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                )
            )
        }

        val type = if (Build.VERSION.SDK_INT >= 26) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }
        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        )
        lp.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
        lp.y = dp(app, 44)

        return try {
            wm.addView(wrapper, lp)
            root = wrapper
            scheduleDismiss(app)
            true
        } catch (_: Exception) {
            root = null
            false
        }
    }

    private fun scheduleDismiss(ctx: Context) {
        pendingDismiss?.let { handler.removeCallbacks(it) }
        val r = Runnable { if (root != null) dismiss(ctx) }
        pendingDismiss = r
        handler.postDelayed(r, DISMISS_DELAY_MS)
    }

    fun dismiss(ctx: Context) {
        pendingDismiss?.let { handler.removeCallbacks(it) }
        pendingDismiss = null
        val v = root ?: return
        root = null
        try {
            val wm = ctx.applicationContext.getSystemService(Context.WINDOW_SERVICE) as? WindowManager
            wm?.removeView(v)
        } catch (_: Exception) {
        }
    }
}
