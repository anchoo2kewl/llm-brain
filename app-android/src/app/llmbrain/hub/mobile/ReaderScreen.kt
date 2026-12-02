package app.llmbrain.hub.mobile

import android.app.Activity
import android.graphics.Color
import android.graphics.Typeface
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.text.style.RelativeSizeSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import android.view.View
import android.view.ViewGroup
import android.widget.AbsListView
import android.widget.BaseAdapter
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.IOException
import java.net.SocketTimeoutException

/**
 * A native view of one terminal's conversation: prompts, answers with their Markdown, and tool calls on one line
 * each. Its input box sends to the same terminal. It asks the hub only for the messages after the last one it has.
 */
internal class ReaderScreen
/**
 * `drafts`: the unsent text of each terminal, kept by the activity under `draftKey`. `pending`:
 * the keys with a send under way, also kept by the activity, so a Reader opened again cannot send twice.
 */
constructor(
    private val activity: Activity,
    private val origin: String,
    private val terminal: Long,
    drafts: Map<String, String>,
    pending: MutableSet<String>,
    private val draftKey: String,
    sent: Sent,
) : LinearLayout(activity) {
    private val list: ListView
    private val status: TextView
    private val rows = Rows()
    private val open = HashSet<Long>()
    private val field: EditText
    private val send: TextView

    /** A send that failed. Apart from `status`, so a good poll does not hide it. */
    private val sendProblem: TextView

    /** The poll thread; another value tells an old thread to end. */
    @Volatile
    private var worker: Thread? = null

    /** Kept across a pause, so the Reader goes on from its last message. `after` moves on the main thread. */
    @Volatile
    private var session = 0L

    @Volatile
    private var after = 0L

    @Volatile
    private var html = false // the hub has no JSON route

    /** Goes up when the terminal's transcript changes (a /clear): older answers are dropped. */
    @Volatile
    private var transcript = 0
    private var polls = 0

    /** What the activity does when a send ends: (draft key, text, null or why it failed). */
    fun interface Sent {
        fun sent(key: String, text: String, problem: String?)
    }

    init {
        orientation = VERTICAL
        setBackgroundColor(color(R.color.background))

        status = TextView(activity)
        status.setTextColor(Color.rgb(0xFB, 0xBF, 0x24))
        status.setPadding(dp(16), dp(12), dp(16), dp(12))
        status.typeface = Look.font(activity, false)
        status.setLineSpacing(0f, 1.2f)
        status.text = "Loading…"
        addView(status)

        list = ListView(activity)
        list.divider = null
        list.adapter = rows
        // Opens at the bottom, and follows new rows only while the newest row is on the screen.
        list.isStackFromBottom = true
        list.transcriptMode = AbsListView.TRANSCRIPT_MODE_NORMAL
        list.setOnItemClickListener { _, _, position, _ ->
            val row = rows.items[position]
            if (row.kind != "user" && row.kind != "assistant") {
                if (!open.remove(row.id)) {
                    open.add(row.id)
                }
                rows.notifyDataSetChanged()
            }
        }
        addView(list, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        sendProblem = TextView(activity)
        sendProblem.setTextColor(Color.rgb(0xFB, 0xBF, 0x24))
        sendProblem.setPadding(dp(12), dp(4), dp(12), 0)
        sendProblem.visibility = GONE
        val input = LinearLayout(activity)
        input.setPadding(dp(8), dp(6), dp(8), dp(6))
        field = EditText(activity)
        field.setText(drafts[draftKey] ?: "")
        field.hint = "Message the agent"
        field.setTextColor(color(R.color.text))
        field.setHintTextColor(color(R.color.muted))
        field.maxLines = 5
        field.typeface = Look.font(activity, false)
        field.textSize = 15f
        send = Look.word(activity, "Send")
        send.isEnabled = !pending.contains(draftKey)
        send.alpha = if (send.isEnabled) 1f else 0.4f
        send.setOnClickListener {
            val text = field.text.toString()
            // Java's trim: it removes only the characters up to U+0020.
            if (text.trim { it <= ' ' }.isEmpty() || pending.contains(draftKey)) {
                return@setOnClickListener
            }
            pending.add(draftKey)
            send.isEnabled = false
            send.alpha = 0.4f
            Thread {
                val problem = sendText(text)
                // The activity ends the send for the Reader on the screen, which can be a new one.
                activity.runOnUiThread { sent.sent(draftKey, text, problem) }
            }.start()
        }
        input.addView(field, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        input.addView(send)
        addView(sendProblem)
        addView(input)
    }

    fun draftKey(): String {
        return draftKey
    }

    /** A send ended. On success the input box empties when it still holds the text: the person can type on. */
    fun finished(text: String, problem: String?) {
        send.isEnabled = true
        send.alpha = 1f
        if (problem == null) {
            if (field.text.toString() == text) {
                field.setText("")
            }
            sendProblem.visibility = GONE
        } else {
            sendProblem.text = problem
            sendProblem.visibility = VISIBLE
        }
    }

    /** The text in the input box, kept while the Terminal shows. */
    fun draft(): String {
        return field.text.toString()
    }

    fun start() {
        if (worker != null) {
            return
        }
        val next = Thread(this::run)
        worker = next
        next.start()
    }

    /** The old thread can still wait on a request; it ends after it, and drops what it got. */
    fun stop() {
        val old = worker
        worker = null
        old?.interrupt()
    }

    private fun current(): Boolean {
        return Thread.currentThread() === worker
    }

    /** The poll loop, away from the main thread. */
    private fun run() {
        while (current()) {
            var live = true
            try {
                // A /clear starts a new transcript for the same terminal: look again now and then.
                if (session == 0L || ReaderFeed.recheckSession(polls++)) {
                    val found = sessionOf()
                    if (!current()) {
                        return
                    }
                    val next = ReaderFeed.transcriptAfterCheck(session, found)
                    if (session != 0L && next != session) {
                        transcript++
                        after = 0
                        html = false
                        val now = transcript
                        activity.runOnUiThread {
                            if (now == transcript) {
                                rows.items = ArrayList()
                                open.clear()
                                rows.notifyDataSetChanged()
                            }
                        }
                    }
                    session = next
                    if (session == 0L) {
                        show(noTranscript)
                        live = false
                    }
                }
                if (session != 0L) {
                    val asked = transcript
                    val page = fetch(session, after)
                    if (!current()) {
                        return
                    }
                    live = page.live
                    val self = Thread.currentThread()
                    activity.runOnUiThread {
                        if (self !== worker || asked != transcript) {
                            return@runOnUiThread // a pause stopped this thread, or the transcript changed; ask again
                        }
                        // The cursor moves only with the rows. The cursor is the hub's: a result folded into a tool row
                        // has a higher id than the row. A page that comes twice adds no row twice (merged).
                        if (page.last > after) {
                            after = page.last
                        }
                        status.visibility = GONE
                        if (page.rows.isNotEmpty()) {
                            rows.items = ReaderFeed.merged(rows.items, page.rows)
                            rows.notifyDataSetChanged()
                        }
                    }
                }
            } catch (e: IOException) {
                show("Cannot reach the hub: " + HubCall.why(e))
            } catch (e: JSONException) {
                show("Cannot reach the hub: " + HubCall.why(e))
            } catch (e: RuntimeException) {
                show("Cannot reach the hub: " + HubCall.why(e))
            }
            try {
                Thread.sleep(ReaderFeed.pollDelay(live))
            } catch (e: InterruptedException) {
                return
            }
        }
    }

    private class Page {
        var rows: List<ReaderFeed.Item> = ArrayList()
        var last = 0L
        var live = false
    }

    /** The JSON route first; the HTML page on a hub without it. */
    private fun fetch(session: Long, after: Long): Page {
        val page = Page()
        if (!html) {
            val reply = HubCall.call(origin, "GET", ReaderFeed.jsonPath(session, after), null, true)
            if (ReaderFeed.lacksJson(reply.code)) {
                html = true
            } else {
                if (reply.code / 100 != 2) {
                    throw IOException("HTTP " + reply.code)
                }
                val body = JSONObject(reply.body)
                val messages = body.optJSONArray("messages") ?: JSONArray() // Go writes null for no messages
                val fresh = ArrayList<ReaderFeed.Item>()
                for (i in 0 until messages.length()) {
                    val m = messages.getJSONObject(i)
                    fresh.add(
                        ReaderFeed.fromMessage(
                            m.getLong("id"), text(m, "role"), text(m, "kind"),
                            m.optBoolean("meta"), text(m, "text"), text(m, "tool_name"),
                            text(m, "tool_use_id"), text(m, "tool_input"), m.optBoolean("is_error"),
                        ),
                    )
                }
                page.rows = ReaderFeed.merged(ArrayList(), fresh)
                page.last = body.optLong("last_id", 0)
                page.live = body.optBoolean("live")
                return page
            }
        }
        val reply = HubCall.call(origin, "GET", ReaderFeed.path(session, after), null)
        page.rows = ReaderFeed.parse(reply.body)
        page.last = reply.lastId
        page.live = reply.live
        return page
    }

    private fun show(message: String) {
        val self = Thread.currentThread()
        activity.runOnUiThread {
            if (self !== worker) {
                return@runOnUiThread
            }
            status.text = message
            status.visibility = VISIBLE
        }
    }

    /** Why there is no transcript, from the last look at the hub's list. */
    @Volatile
    private var noTranscript = ""

    /** The transcript of the terminal: session_id in GET /api/terminals, or 0 (then `noTranscript` says why). */
    private fun sessionOf(): Long {
        val all = JSONArray(HubCall.call(origin, "GET", "/api/terminals", null).body)
        for (i in 0 until all.length()) {
            val t = all.getJSONObject(i)
            if (t.optLong("id") == terminal) {
                noTranscript = SessionBoard.noTranscript(true, SessionBoard.isShell(text(t, "provider"), text(t, "cli")))
                return t.optLong("session_id", 0)
            }
        }
        noTranscript = SessionBoard.noTranscript(false, false)
        return 0
    }

    /** The text and Enter, as the hub's workspace page sends them. Null when it went, else why not. */
    private fun sendText(text: String): String? {
        return try {
            val body = JSONObject().put("text", text).put("keys", JSONArray().put("Enter"))
            HubCall.call(origin, "POST", "/api/terminals/$terminal/send", body.toString())
            null
        } catch (e: SocketTimeoutException) {
            // The hub can have sent it: a second send could type it twice.
            "No answer from the hub. Your text is still here. Check the terminal before you send it again."
        } catch (e: IOException) {
            "Not sent. Your text is still here. " + HubCall.why(e) // never null: null means sent
        } catch (e: JSONException) {
            "Not sent. Your text is still here. " + HubCall.why(e) // never null: null means sent
        }
    }

    private inner class Rows : BaseAdapter() {
        var items: List<ReaderFeed.Item> = ArrayList()

        override fun getCount(): Int {
            return items.size
        }

        override fun getItem(position: Int): Any {
            return items[position]
        }

        override fun getItemId(position: Int): Long {
            return items[position].id
        }

        override fun hasStableIds(): Boolean {
            return true
        }

        override fun getView(position: Int, reuse: View?, parent: ViewGroup?): View {
            val view = reuse as? TextView ?: TextView(activity)
            val row = items[position]
            view.setTextColor(color(R.color.text))
            view.setTextSize(15f)
            view.typeface = Look.font(activity, false)
            view.setLineSpacing(0f, 1.15f)
            view.setTextIsSelectable(false)
            view.setPadding(dp(12), dp(6), dp(12), dp(6))
            view.setBackgroundColor(if (row.kind == "user") color(R.color.card) else Color.TRANSPARENT)
            view.text = text(row)
            return view
        }
    }

    private fun text(row: ReaderFeed.Item): CharSequence {
        val out = SpannableStringBuilder()
        when (row.kind) {
            "user" -> {
                append(out, "❯ ", StyleSpan(Typeface.BOLD), ForegroundColorSpan(color(R.color.accent)))
                out.append(row.text)
                return out
            }
            "assistant" -> {
                for (block in row.blocks) {
                    if (out.isNotEmpty()) {
                        out.append("\n\n")
                    }
                    if (block.kind == "heading") {
                        append(out, block.text, StyleSpan(Typeface.BOLD), RelativeSizeSpan(1.15f))
                    } else if (block.kind == "code") {
                        code(out, block.text, false)
                    } else {
                        for (part in ReaderFeed.inline(block.text)) {
                            if (part[0] == "b") {
                                append(out, part[1], StyleSpan(Typeface.BOLD))
                            } else if (part[0] == "code") {
                                append(
                                    out, part[1], TypefaceSpan("monospace"),
                                    BackgroundColorSpan(color(R.color.card)),
                                )
                            } else {
                                out.append(part[1])
                            }
                        }
                    }
                }
                return out
            }
        }
        val isOpen = open.contains(row.id)
        val line = when (row.kind) {
            "tool" -> ReaderFeed.toolLine(row)
            "result" -> "Result: " + firstLine(row.text)
            "thinking" -> "Thinking…"
            else -> "Context: " + firstLine(row.text)
        }
        append(
            out, (if (isOpen) "▾ " else "▸ ") + line,
            ForegroundColorSpan(if (row.failed) Color.rgb(0xF8, 0x71, 0x71) else color(R.color.muted)),
        )
        // The body is made only when the row is open.
        if (isOpen) {
            if (row.kind == "tool") {
                code(out.append("\n"), row.text, false)
                val output = row.output
                if (output != null) {
                    code(out.append("\n"), output, row.failed)
                }
            } else {
                code(out.append("\n"), row.text, row.failed)
            }
        }
        return out
    }

    /** Long output is cut: the terminal has all of it. */
    private fun code(out: SpannableStringBuilder, text: String, failed: Boolean) {
        val shown = if (text.isEmpty()) {
            "(no output)"
        } else if (text.length > CODE_LIMIT) {
            text.substring(0, CODE_LIMIT) + "\n… (" + (text.length - CODE_LIMIT) + " more characters)"
        } else {
            text
        }
        append(
            out, shown, TypefaceSpan("monospace"), RelativeSizeSpan(0.85f),
            BackgroundColorSpan(Color.rgb(0x0D, 0x11, 0x17)),
            ForegroundColorSpan(if (failed) Color.rgb(0xF8, 0x71, 0x71) else color(R.color.text)),
        )
    }

    private fun color(id: Int): Int {
        return resources.getColor(id, activity.theme)
    }

    private fun dp(value: Int): Int {
        return Math.round(value * resources.displayMetrics.density)
    }

    private companion object {
        const val CODE_LIMIT = 6000

        /** optString gives the text "null" for a JSON null. */
        fun text(m: JSONObject, key: String): String {
            return if (m.isNull(key)) "" else m.optString(key, "")
        }

        fun append(out: SpannableStringBuilder, text: String, vararg spans: Any) {
            val start = out.length
            out.append(text)
            for (span in spans) {
                out.setSpan(span, start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
        }

        fun firstLine(text: String): String {
            val end = text.indexOf('\n')
            return if (end < 0) text else text.substring(0, end)
        }
    }
}
