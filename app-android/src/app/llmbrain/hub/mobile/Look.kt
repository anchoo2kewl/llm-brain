package app.llmbrain.hub.mobile

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.widget.ImageButton
import android.widget.TextView

/**
 * The look of the native screens, the same as the iPhone app's Look.swift: the hub's dark colours (res/values) and
 * the JetBrains Mono font that the hub and the desktop app use. Buttons are flat: an icon or a word, at least
 * 48 dp, never a pill.
 */
internal object Look {
    private var regular: Typeface? = null
    private var bold: Typeface? = null

    /** JetBrains Mono from the APK, else the system's monospace font. */
    fun font(context: Context, isBold: Boolean): Typeface {
        val cached = if (isBold) bold else regular
        if (cached != null) {
            return cached
        }
        val made = try {
            Typeface.createFromAsset(context.assets, if (isBold) "JetBrainsMono-Bold.ttf" else "JetBrainsMono-Regular.ttf")
        } catch (e: RuntimeException) {
            if (isBold) Typeface.create(Typeface.MONOSPACE, Typeface.BOLD) else Typeface.MONOSPACE
        }
        if (isBold) bold = made else regular = made
        return made
    }

    fun dp(context: Context, value: Int): Int {
        return Math.round(value * context.resources.displayMetrics.density)
    }

    fun color(context: Context, id: Int): Int {
        return context.resources.getColor(id, context.theme)
    }

    fun tone(context: Context, tone: SessionBoard.Tone): Int {
        return color(
            context,
            when (tone) {
                SessionBoard.Tone.ACCENT -> R.color.accent
                SessionBoard.Tone.GOOD -> R.color.good
                SessionBoard.Tone.WAITING -> R.color.waiting
                SessionBoard.Tone.BLOCKED -> R.color.blocked
                SessionBoard.Tone.BAD -> R.color.bad
                SessionBoard.Tone.MUTED -> R.color.muted
            },
        )
    }

    fun text(context: Context, value: String, sp: Float, colour: Int, isBold: Boolean): TextView {
        val view = TextView(context)
        view.text = value
        view.textSize = sp
        view.setTextColor(color(context, colour))
        view.typeface = font(context, isBold)
        view.includeFontPadding = false
        return view
    }

    /** A touch shows as a ripple on the view's own background. */
    fun pressable(context: Context, base: Int): RippleDrawable {
        val ripple = ColorStateList.valueOf(Color.argb(0x40, 0x8F, 0x96, 0xFF))
        val mask = GradientDrawable()
        mask.setColor(Color.WHITE)
        mask.cornerRadius = dp(context, 10).toFloat()
        val shape = GradientDrawable()
        shape.setColor(base)
        shape.cornerRadius = dp(context, 10).toFloat()
        return RippleDrawable(ripple, shape, mask)
    }

    /** An icon button: 48 by 48 dp, no frame. `label` is what TalkBack reads, and what the screenshot job taps. */
    fun icon(context: Context, drawable: Int, label: String): ImageButton {
        val view = ImageButton(context)
        view.setImageResource(drawable)
        view.contentDescription = label
        view.background = pressable(context, Color.TRANSPARENT)
        val size = dp(context, 48)
        view.minimumWidth = size
        view.minimumHeight = size
        val pad = dp(context, 12)
        view.setPadding(pad, pad, pad, pad)
        return view
    }

    /** A word button in the accent colour: 48 dp tall, no frame. */
    fun word(context: Context, label: String): TextView {
        val view = text(context, label, 16f, R.color.accent, true)
        view.gravity = Gravity.CENTER
        view.minHeight = dp(context, 48)
        view.minWidth = dp(context, 48)
        view.setPadding(dp(context, 12), 0, dp(context, 12), 0)
        view.background = pressable(context, Color.TRANSPARENT)
        view.isClickable = true
        view.isFocusable = true
        return view
    }
}
