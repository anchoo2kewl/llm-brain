package app.llmbrain.hub.mobile

import android.app.Activity
import android.view.ViewGroup
import android.widget.PopupMenu
import android.widget.TextView

/**
 * The terminal's key row: the keys that fit the width, in TerminalRules.KEYS order, then "More keys" with the
 * rest in a menu. No key shows in part. A fold or a turn measures again.
 */
internal class KeyRow(
    private val activity: Activity,
    private val keys: List<TerminalRules.Key>,
    make: (TerminalRules.Key) -> TextView,
    private val press: (String) -> Unit,
) : ViewGroup(activity) {
    private val gap = Look.dp(activity, 8)
    private val height48 = Look.dp(activity, 48)
    private val buttons = keys.map(make)
    private val more = make(TerminalRules.Key("more", "⋯", "More keys"))
    private var shown = keys.size

    init {
        for ((i, button) in buttons.withIndex()) {
            val key = keys[i]
            button.contentDescription = key.spoken
            button.setOnClickListener { press(key.name) }
            addView(button)
        }
        more.contentDescription = "More keys"
        more.setOnClickListener { showMore() }
        addView(more)
    }

    fun button(name: String): TextView? {
        return buttons.getOrNull(keys.indexOfFirst { it.name == name })
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val unbound = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        val tall = MeasureSpec.makeMeasureSpec(height48, MeasureSpec.EXACTLY)
        for (i in 0 until childCount) {
            getChildAt(i).measure(unbound, tall)
        }
        val room = width - paddingLeft - paddingRight
        shown = TerminalRules.keysThatFit(buttons.map { it.measuredWidth }, room, gap, more.measuredWidth)
        setMeasuredDimension(width, height48 + paddingTop + paddingBottom)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        var x = paddingLeft
        val top = paddingTop
        for ((i, button) in buttons.withIndex()) {
            // INVISIBLE, not GONE: no new layout pass, and no touch, focus or TalkBack on a key in the menu.
            button.visibility = if (i < shown) VISIBLE else INVISIBLE
            if (i < shown) {
                button.layout(x, top, x + button.measuredWidth, top + height48)
                x += button.measuredWidth + gap
            } else {
                button.layout(0, 0, 0, 0) // in the More menu: no part of it shows
            }
        }
        more.visibility = if (shown < buttons.size) VISIBLE else INVISIBLE
        if (shown < buttons.size) {
            more.layout(x, top, x + more.measuredWidth, top + height48)
        } else {
            more.layout(0, 0, 0, 0)
        }
    }

    private fun showMore() {
        if (shown >= keys.size) {
            return
        }
        val menu = PopupMenu(activity, more)
        for (i in shown until keys.size) {
            menu.menu.add(0, i, i, keys[i].label + "  " + keys[i].spoken)
        }
        menu.setOnMenuItemClickListener { item ->
            keys.getOrNull(item.itemId)?.let { press(it.name) }
            true
        }
        menu.show()
    }
}
