package app.llmbrain.hub.mobile

import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.AbsListView
import android.widget.BaseAdapter
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.IOException

/**
 * The first screen of a hub: its open sessions, the ones that need you first, as the iPhone app's SessionsView.
 * It asks the hub for `GET /api/terminals` every few seconds while it runs.
 */
internal class SessionsPane(
    private val activity: Activity,
    /** The address in use, or null while the app checks the addresses. */
    private val origin: () -> String?,
    private val listener: Listener,
) : LinearLayout(activity) {
    interface Listener {
        fun open(session: Session)
        fun showHubs()
        fun hubPages(path: String)
        fun listChanged(sessions: List<Session>)

        /** The hub did not answer: another address of the hub can. */
        fun listFailed()
    }

    private val problem: TextView
    private val list: ListView
    private val rows = Rows()
    private val timer = Handler(Looper.getMainLooper())
    private val tick = Runnable { refresh() }
    private var running = false
    private var asking = false
    private var loaded = false
    private var round = 0 // changes with each start, so a late reply from before a stop is dropped

    /** The open session, which the list marks. */
    var selected = 0L
        set(value) {
            field = value
            rows.notifyDataSetChanged()
        }

    init {
        orientation = VERTICAL
        setBackgroundColor(Look.color(activity, R.color.background))

        val header = LinearLayout(activity)
        header.gravity = Gravity.CENTER_VERTICAL
        header.setPadding(dp(16), dp(4), dp(4), dp(4))
        val title = Look.text(activity, "Sessions", 26f, R.color.text, true)
        title.isFocusable = true
        header.addView(title, LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        // The hub's own pages: there a person starts a new session.
        val pages = Look.icon(activity, R.drawable.ic_pages, "Hub pages")
        pages.setOnClickListener { listener.hubPages(HubAddress.START) }
        header.addView(pages)
        val hubs = Look.icon(activity, R.drawable.ic_hubs, "Hubs")
        hubs.setOnClickListener { listener.showHubs() }
        val spaced = LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        spaced.leftMargin = dp(8)
        header.addView(hubs, spaced)
        addView(header)

        problem = Look.text(activity, "Connecting…", 14f, R.color.muted, false)
        problem.setPadding(dp(16), dp(4), dp(16), dp(8))
        addView(problem)

        list = ListView(activity)
        list.divider = null
        list.adapter = rows
        list.selector = Look.pressable(activity, Color.TRANSPARENT)
        list.clipToPadding = false
        list.setPadding(dp(12), 0, dp(12), dp(16))
        list.overScrollMode = View.OVER_SCROLL_IF_CONTENT_SCROLLS
        list.transcriptMode = AbsListView.TRANSCRIPT_MODE_DISABLED
        list.setOnItemClickListener { _, _, position, _ ->
            val row = rows.items[position]
            if (row is SessionBoard.Row.Item) {
                listener.open(row.session)
            }
        }
        list.setOnItemLongClickListener { _, _, position, _ ->
            val row = rows.items.getOrNull(position)
            if (row is SessionBoard.Row.Item) {
                SessionActions.show(activity, row.session, origin(), { listener.open(row.session) }, this::refresh)
                true
            } else {
                false
            }
        }
        addView(list, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
    }

    fun loaded(): Boolean {
        return loaded
    }

    /** Ask now, then every few seconds. */
    fun start() {
        if (running) {
            return
        }
        running = true
        round++
        refresh()
    }

    fun stop() {
        running = false
        round++
        asking = false
        timer.removeCallbacks(tick)
    }

    /** Ask now, for example when the address in use changes. */
    fun refresh() {
        timer.removeCallbacks(tick)
        if (!running) {
            return
        }
        val from = origin()
        if (from == null || asking) {
            timer.postDelayed(tick, REFRESH_MILLIS)
            return
        }
        asking = true
        val asked = round
        Thread {
            var sessions: List<Session>? = null
            var why = ""
            try {
                sessions = parse(HubCall.call(from, "GET", "/api/terminals", null).body)
            } catch (e: IOException) {
                why = HubCall.why(e)
            } catch (e: JSONException) {
                why = HubCall.why(e)
            } catch (e: RuntimeException) {
                why = HubCall.why(e)
            }
            activity.runOnUiThread {
                if (asked != round || activity.isDestroyed) {
                    return@runOnUiThread
                }
                asking = false
                if (sessions != null) {
                    show(sessions)
                } else {
                    problem.text = "Cannot reach the hub: $why"
                    problem.setTextColor(Look.color(activity, R.color.bad))
                    problem.visibility = VISIBLE
                    listener.listFailed()
                }
                timer.postDelayed(tick, REFRESH_MILLIS)
            }
        }.start()
    }

    private fun show(sessions: List<Session>) {
        loaded = true
        rows.items = SessionBoard.rows(sessions)
        rows.notifyDataSetChanged()
        problem.setTextColor(Look.color(activity, R.color.muted))
        problem.text = "No open sessions on this hub."
        problem.visibility = if (rows.items.isEmpty()) VISIBLE else GONE
        listener.listChanged(sessions)
    }

    private inner class Rows : BaseAdapter() {
        var items: List<SessionBoard.Row> = ArrayList()

        override fun getCount(): Int = items.size

        override fun getItem(position: Int): Any = items[position]

        override fun getItemId(position: Int): Long {
            val row = items[position]
            return if (row is SessionBoard.Row.Item) row.session.id else -position.toLong() - 1
        }

        override fun getViewTypeCount(): Int = 2

        override fun getItemViewType(position: Int): Int = if (items[position] is SessionBoard.Row.Item) 1 else 0

        override fun areAllItemsEnabled(): Boolean = false

        override fun isEnabled(position: Int): Boolean = items[position] is SessionBoard.Row.Item

        override fun getView(position: Int, reuse: View?, parent: ViewGroup?): View {
            return when (val row = items[position]) {
                is SessionBoard.Row.Heading -> heading(row, reuse as? TextView)
                is SessionBoard.Row.Item -> item(row, reuse as? SessionRow ?: SessionRow())
            }
        }
    }

    private fun heading(row: SessionBoard.Row.Heading, reuse: TextView?): TextView {
        val view = reuse ?: Look.text(activity, "", 14f, R.color.muted, true)
        view.text = row.text
        view.setTextColor(Look.tone(activity, row.tone))
        view.setPadding(dp(4), dp(16), dp(4), dp(8))
        return view
    }

    private fun item(row: SessionBoard.Row.Item, view: SessionRow): View {
        val s = row.session
        val tone = Look.tone(activity, SessionBoard.tone(s))
        view.dot.setTextColor(tone)
        view.title.text = SessionBoard.title(s)
        view.state.text = SessionBoard.statusLine(s, System.currentTimeMillis() / 1000)
        view.state.setTextColor(tone)
        view.meta.text = SessionBoard.mark(s) + "  " + SessionBoard.meta(s)
        view.place.text = s.host + " · " + SessionBoard.folder(s)
        val ask = if (row.asks) SessionBoard.plainAsk(s.ask) else ""
        view.ask.text = ask
        view.ask.visibility = if (ask.isEmpty()) GONE else VISIBLE
        val card = GradientDrawable()
        card.cornerRadius = dp(12).toFloat()
        card.setColor(Look.color(activity, if (s.id == selected) R.color.selected else R.color.card))
        view.body.background = card
        view.contentDescription = SessionBoard.title(s) + ". " + SessionBoard.stateLabel(s) + ". " + s.host
        return view
    }

    /** One session: a state dot, then the title, the state, the CLI and the place, and what it asks. */
    private inner class SessionRow : LinearLayout(activity) {
        val body = LinearLayout(activity)
        val dot = Look.text(activity, "●", 16f, R.color.muted, false)
        val title = Look.text(activity, "", 16f, R.color.text, true)
        val state = Look.text(activity, "", 14f, R.color.muted, false)
        val meta = Look.text(activity, "", 13f, R.color.text, false)
        val place = Look.text(activity, "", 13f, R.color.muted, false)
        val ask = Look.text(activity, "", 14f, R.color.text, false)

        init {
            setPadding(0, dp(3), 0, dp(3))
            body.setPadding(dp(12), dp(12), dp(12), dp(12))
            body.minimumHeight = dp(64)
            dot.setPadding(0, dp(1), dp(10), 0)
            body.addView(dot)
            val lines = LinearLayout(activity)
            lines.orientation = VERTICAL
            title.maxLines = 2
            title.ellipsize = TextUtils.TruncateAt.END
            for (line in arrayOf(meta, place)) {
                line.setSingleLine(true)
                line.ellipsize = TextUtils.TruncateAt.END
            }
            place.ellipsize = TextUtils.TruncateAt.MIDDLE
            ask.maxLines = 3
            ask.ellipsize = TextUtils.TruncateAt.END
            ask.setPadding(dp(10), dp(6), dp(10), dp(6))
            val askBox = GradientDrawable()
            askBox.cornerRadius = dp(8).toFloat()
            askBox.setColor(Color.argb(0x1F, 0xFB, 0xBF, 0x24))
            ask.background = askBox
            lines.addView(title)
            for (line in arrayOf(state, meta, place, ask)) {
                val gap = LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                gap.topMargin = dp(if (line === ask) 8 else 4)
                lines.addView(line, gap)
            }
            body.addView(lines, LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            addView(body, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
    }

    private fun dp(value: Int): Int {
        return Look.dp(activity, value)
    }

    companion object {
        /** As the iPhone app: a small list every few seconds. */
        const val REFRESH_MILLIS = 4000L

        /** The hub's list. A field that is missing or null gives "" or 0. */
        fun parse(json: String): List<Session> {
            val all = JSONArray(json)
            val out = ArrayList<Session>()
            for (i in 0 until all.length()) {
                val t = all.getJSONObject(i)
                out.add(
                    SessionBoard.session(
                        { key -> text(t, key) }, { key -> t.optLong(key, 0) },
                        { key -> if (t.isNull(key)) null else t.optBoolean(key) }, choices(t.optJSONArray("choices")),
                    ),
                )
            }
            return out
        }

        private fun choices(all: JSONArray?): List<Choice> {
            val out = ArrayList<Choice>()
            for (i in 0 until (all?.length() ?: 0)) {
                val c = all!!.optJSONObject(i) ?: continue
                val keys = c.optJSONArray("keys")
                out.add(
                    Choice(
                        text(c, "key"), (0 until (keys?.length() ?: 0)).map { keys!!.optString(it, "") },
                        text(c, "label"), text(c, "detail"), c.optBoolean("text", false),
                    ),
                )
            }
            return out
        }

        /** optString gives the text "null" for a JSON null. */
        private fun text(t: JSONObject, key: String): String {
            return if (t.isNull(key)) "" else t.optString(key, "")
        }
    }
}
