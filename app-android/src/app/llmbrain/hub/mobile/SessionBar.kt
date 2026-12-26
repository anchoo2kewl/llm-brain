package app.llmbrain.hub.mobile

import android.app.Activity
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.TextView

/**
 * The compact bar above a session, as the iPhone app's: back to the list, the session's title and state, the
 * Terminal/Reader switch, the session switcher and a menu. No hub address: the list's Hubs button has it.
 */
internal class SessionBar(private val activity: Activity, private val listener: Listener) : LinearLayout(activity) {
    interface Listener {
        fun backToList()
        fun sessionLinks()
        fun toggleMode()
        fun open(session: Session)
        fun reload()
        fun hubPages(path: String)
        fun showHubs()
        fun scrollSpeed()
    }

    /** More offers Scroll speed while a native terminal shows. */
    var meterOffered = false

    /** The hub has text sessions, kits and instincts. */
    var textOffered = false

    /** Links reads the Reader and the terminal. On the hub's Text page a person taps the link itself. */
    var linksOffered = true

    private val title: TextView
    private val subtitle: TextView
    private val back: ImageButton
    private val links: ImageButton
    private val mode: ImageButton
    private val switcher: ImageButton
    private var sessions: List<Session> = ArrayList()
    private var current = 0L

    init {
        gravity = Gravity.CENTER_VERTICAL
        setBackgroundColor(Look.color(activity, R.color.background))
        val gap = Look.dp(activity, 4)
        setPadding(gap, 0, gap, 0)
        back = Look.icon(activity, R.drawable.ic_back, "Sessions")
        back.setOnClickListener { listener.backToList() }
        addView(back)

        val lines = LinearLayout(activity)
        lines.orientation = VERTICAL
        lines.setPadding(gap, 0, gap, 0)
        title = Look.text(activity, "", 15f, R.color.text, true)
        subtitle = Look.text(activity, "", 12f, R.color.muted, false)
        for (line in arrayOf(title, subtitle)) {
            line.setSingleLine(true)
            line.ellipsize = TextUtils.TruncateAt.END
            lines.addView(line)
        }
        subtitle.setPadding(0, Look.dp(activity, 3), 0, 0)
        addView(lines, LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        // 48 dp touch areas with 8 dp between them.
        links = Look.icon(activity, R.drawable.ic_link, "Session links")
        links.setOnClickListener { listener.sessionLinks() }
        mode = Look.icon(activity, R.drawable.ic_reader, "Show as text")
        mode.setOnClickListener { listener.toggleMode() }
        switcher = Look.icon(activity, R.drawable.ic_switch, "Switch session")
        switcher.setOnClickListener { showSwitcher() }
        val more = Look.icon(activity, R.drawable.ic_more, "More")
        more.setOnClickListener { showMore(it) }
        for (button in arrayOf(links, mode, switcher, more)) {
            val spaced = LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            spaced.leftMargin = Look.dp(activity, 8)
            addView(button, spaced)
        }
    }

    /**
     * `session`: the open one, or null for the hub pages. `reader`: null hides the switch (a shell, or the hub
     * pages), else whether the Reader shows. `backShown`: false in the wide layout, where the list is on the screen.
     */
    fun show(session: Session?, id: Long, reader: Boolean?, backShown: Boolean) {
        current = id
        links.visibility = if (id > 0 && linksOffered) View.VISIBLE else View.GONE
        back.visibility = if (backShown) View.VISIBLE else View.GONE
        if (session != null) {
            title.text = SessionBoard.title(session)
            // A narrow bar has no room for the host: the session list shows it.
            subtitle.text = SessionBoard.stateLabel(session) + " · " + SessionBoard.mark(session) +
                (if (backShown) "" else " · " + session.host)
            subtitle.setTextColor(Look.tone(activity, SessionBoard.tone(session)))
        } else {
            title.text = if (id > 0) "Session $id" else "Hub pages"
            subtitle.text = if (id > 0) "Not on the hub's list" else "The hub's own pages"
            subtitle.setTextColor(Look.color(activity, R.color.muted))
        }
        mode.visibility = if (reader == null) View.GONE else View.VISIBLE
        if (reader != null) {
            mode.setImageResource(if (reader) R.drawable.ic_terminal else R.drawable.ic_reader)
            mode.contentDescription = if (reader) "Show the terminal" else "Show as text"
        }
    }

    fun sessions(all: List<Session>) {
        sessions = SessionBoard.everything(all)
        switcher.visibility = if (sessions.isEmpty()) View.GONE else View.VISIBLE
    }

    private fun showSwitcher() {
        val menu = PopupMenu(activity, switcher)
        val shown = sessions // the list can change while the menu is open: a tap picks from this one
        for ((i, s) in shown.withIndex()) {
            val mark = if (s.id == current) "✓ " else ""
            menu.menu.add(0, i, i, mark + SessionBoard.title(s) + " · " + SessionBoard.stateLabel(s))
        }
        menu.setOnMenuItemClickListener { item ->
            shown.getOrNull(item.itemId)?.let { listener.open(it) }
            true
        }
        menu.show()
    }

    private fun showMore(anchor: View) {
        val menu = PopupMenu(activity, anchor)
        if (meterOffered) {
            menu.menu.add(0, 3, 0, "Scroll speed (on or off)")
        }
        menu.menu.add(0, 0, 1, "Reload")
        menu.menu.add(0, 1, 2, "Hub pages")
        if (textOffered) {
            menu.menu.add(0, 7, 3, "New text session")
            menu.menu.add(0, 5, 4, "Kits and modes")
            menu.menu.add(0, 6, 5, "Instincts")
        }
        menu.menu.add(0, 4, 6, "Hub settings")
        menu.menu.add(0, 2, 7, "Hubs")
        menu.setOnMenuItemClickListener { item ->
            when (item.itemId) {
                3 -> listener.scrollSpeed()
                0 -> listener.reload()
                1 -> listener.hubPages(HubAddress.START)
                7 -> listener.hubPages("/chats/new")
                4 -> listener.hubPages("/settings")
                5 -> listener.hubPages("/kits")
                6 -> listener.hubPages("/instincts")
                else -> listener.showHubs()
            }
            true
        }
        menu.show()
    }
}
