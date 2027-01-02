package app.llmbrain.hub.mobile

import android.app.Activity
import android.graphics.Color
import android.graphics.Typeface
import android.os.SystemClock
import android.text.style.URLSpan
import android.text.Selection
import android.text.Spannable
import android.text.method.LinkMovementMethod
import android.view.MotionEvent
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.text.style.RelativeSizeSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.widget.AbsListView
import android.widget.BaseAdapter
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.PopupMenu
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
 * `box`: the sent texts that the transcript does not show yet, also the activity's, so they stay across a switch.
 */
constructor(
    private val activity: Activity,
    private val origin: String,
    private val terminal: Long,
    drafts: Map<String, String>,
    private val pending: MutableSet<String>,
    private val draftKey: String,
    private val box: Outbox.Box,
    private val sent: Sent,
) : LinearLayout(activity) {
    private val list: ListView
    private val status: TextView
    private val rows = Rows()
    private val open = HashSet<Long>()
    private val hide = Look.icon(activity, R.drawable.ic_keyboard_hide, "Hide the keyboard")
    private val field: MessageField
    private val send: TextView

    /**
     * The first poll ended: the Reader knows its last message id or that there is no transcript. Before it, a sent
     * text could match an older row with the same text.
     */
    private var ready = false

    /** Wakes the poll at once after a send, so the text's row comes soon. */
    private val wakeLock = Object()
    private var woken = false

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

    /** What the activity does when a send ends: (draft key, the local bubble's id, null or why it failed). */
    fun interface Sent {
        fun sent(key: String, local: Long, problem: String?)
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
        list.setOnItemClickListener { _, view, position, _ ->
            val row = rows.row(position)
            if (row.kind == "local") {
                val local = box.find(row.id)
                if (local != null && local.state == Outbox.State.FAILED) {
                    failedMenu(view, local)
                }
            } else if (row.kind != "user" && row.kind != "assistant") {
                if (!open.remove(row.id)) {
                    open.add(row.id)
                }
                rows.notifyDataSetChanged()
            }
        }
        addView(list, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        val input = LinearLayout(activity)
        input.setPadding(dp(8), dp(6), dp(8), dp(6))
        field = MessageField(activity)
        field.setText(drafts[draftKey] ?: "")
        field.hint = "Message the agent"
        field.setTextColor(color(R.color.text))
        field.setHintTextColor(color(R.color.muted))
        field.maxLines = 5
        field.typeface = Look.font(activity, false)
        field.textSize = 15f
        send = Look.word(activity, "Send")
        updateSend()
        send.setOnClickListener {
            val text = field.text.toString()
            // Java's trim: it removes only the characters up to U+0020.
            if (text.trim { it <= ' ' }.isEmpty() || !ready || pending.contains(draftKey)) {
                return@setOnClickListener
            }
            // The text shows at once as a local bubble; the transcript row takes its place when it comes.
            field.setText("")
            if (hide.visibility == VISIBLE) hideKeyboard()
            deliver(box.add(text, after, SystemClock.elapsedRealtime()))
            list.setSelection(rows.count - 1)
        }
        field.onSend { if (send.isEnabled) send.performClick() }
        hide.visibility = GONE
        hide.setOnClickListener { hideKeyboard() }
        input.addView(hide)
        input.addView(field, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        input.addView(send)
        addView(input)
    }

    /** A failed bubble: Retry, or Edit, which puts its text back in the input box. */
    private fun failedMenu(anchor: View, local: Outbox.Local) {
        val menu = PopupMenu(activity, anchor)
        menu.menu.add(0, 0, 0, "Retry")
        menu.menu.add(0, 1, 1, "Edit")
        menu.setOnMenuItemClickListener { item ->
            if (item.itemId == 0) {
                if (!pending.contains(draftKey) && Outbox.retry(box, local, SystemClock.elapsedRealtime())) {
                    deliver(local)
                }
            } else {
                val draft = Outbox.edit(box, local, field.text.toString())
                if (draft != null) {
                    field.setText(draft)
                    field.setSelection(draft.length)
                    field.requestFocus()
                    rows.notifyDataSetChanged()
                }
            }
            true
        }
        menu.show()
    }

    fun keyboardVisible(visible: Boolean) {
        hide.visibility = if (visible) VISIBLE else GONE
    }

    private fun hideKeyboard() {
        activity.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(windowToken, 0)
        field.clearFocus()
    }

    private fun updateSend() {
        send.isEnabled = ready && !pending.contains(draftKey)
        send.alpha = if (send.isEnabled) 1f else 0.4f
    }

    /** On the main thread. */
    private fun becomeReady() {
        if (!ready) {
            ready = true
            updateSend()
        }
    }

    private fun deliver(local: Outbox.Local) {
        pending.add(draftKey)
        updateSend()
        rows.notifyDataSetChanged()
        Thread {
            val problem = sendText(local.text)
            // The activity ends the send for the Reader on the screen, which can be a new one.
            activity.runOnUiThread { sent.sent(draftKey, local.id, problem) }
        }.start()
    }

    fun linkText() = rows.items.takeLast(16).joinToString("\n") { it.text.takeLast(2048) }

    fun draftKey(): String {
        return draftKey
    }

    /** A send ended; the activity set its bubble's mark. A text the hub took makes the poll ask at once. */
    fun finished(problem: String?) {
        updateSend()
        rows.notifyDataSetChanged()
        if (problem == null) {
            synchronized(wakeLock) {
                woken = true
                wakeLock.notifyAll()
            }
        }
    }

    /** The text in the input box, kept while the Terminal shows. */
    fun draft(): String {
        return field.text.toString()
    }

    /** An answer wants typed text: the input box gets the focus and the keyboard. */
    fun typeAnswer() {
        field.requestFocus()
        activity.getSystemService(InputMethodManager::class.java)?.showSoftInput(field, 0)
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
                    activity.runOnUiThread {
                        box.transcript(next) // before the page of this transcript is matched: it posts later
                        if (next == 0L) {
                            becomeReady() // no transcript yet: any row of the first one is later than a send
                            if (box.locals.isNotEmpty()) {
                                rows.notifyDataSetChanged() // a bubble's mark, as "Queued", changes with time
                            }
                        }
                    }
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
                        becomeReady()
                        if (page.rows.isNotEmpty()) {
                            rows.items = ReaderFeed.merged(rows.items, page.rows)
                            Outbox.match(box, page.rows)
                        }
                        if (page.rows.isNotEmpty() || box.locals.isNotEmpty()) {
                            rows.notifyDataSetChanged() // also a bubble's mark, as "Queued", changes with time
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
                synchronized(wakeLock) {
                    if (!woken) {
                        wakeLock.wait(ReaderFeed.pollDelay(live))
                    }
                    woken = false
                }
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

    /** The transcript's rows, then the local bubbles (kind "local", negative ids) below them. */
    private inner class Rows : BaseAdapter() {
        var items: List<ReaderFeed.Item> = ArrayList()

        fun row(position: Int): ReaderFeed.Item {
            return if (position < items.size) {
                items[position]
            } else {
                val local = box.locals[position - items.size]
                ReaderFeed.Item(local.id, "local", local.text)
            }
        }

        override fun getCount(): Int {
            return items.size + box.locals.size
        }

        override fun getItem(position: Int): Any {
            return row(position)
        }

        override fun getItemId(position: Int): Long {
            return row(position).id
        }

        override fun hasStableIds(): Boolean {
            return true
        }

        override fun getView(position: Int, reuse: View?, parent: ViewGroup?): View {
            val view = reuse as? TextView ?: TextView(activity)
            val row = row(position)
            view.setTextColor(color(R.color.text))
            view.setTextSize(15f)
            view.typeface = Look.font(activity, false)
            view.setLineSpacing(0f, 1.15f)
            view.setTextIsSelectable(false)
            view.setPadding(dp(12), dp(6), dp(12), dp(6))
            view.setBackgroundColor(if (row.kind == "user" || row.kind == "local") color(R.color.card) else Color.TRANSPARENT)
            val content = SpannableStringBuilder(text(row))
            for ((range, target) in TerminalRules.webLinks(content.toString())) {
                content.setSpan(URLSpan(target), range.first, range.last + 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            view.text = content
            val links = (view.text as? Spanned)?.getSpans(0, view.text.length, URLSpan::class.java).orEmpty()
            view.movementMethod = if (links.isEmpty()) null else rowLinks
            // Non-link taps still belong to the list (tool details and failed-message actions).
            view.isClickable = false
            view.isFocusable = false
            view.isLongClickable = false
            view.setLinkTextColor(color(R.color.accent))
            return view
        }
    }

    private val rowLinks = object : LinkMovementMethod() {
        override fun onTouchEvent(view: TextView, text: Spannable, event: MotionEvent): Boolean {
            if (event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL) {
                Selection.removeSelection(text)
            }
            if (event.actionMasked == MotionEvent.ACTION_DOWN || event.actionMasked == MotionEvent.ACTION_UP) {
                val layout = view.layout ?: return false
                val x = event.x - view.totalPaddingLeft + view.scrollX
                val y = event.y - view.totalPaddingTop + view.scrollY
                if (y < 0 || y >= layout.height) return false
                val line = layout.getLineForVertical(y.toInt())
                if (x < layout.getLineLeft(line) || x >= layout.getLineRight(line)) return false
                val offset = layout.getOffsetForHorizontal(line, x)
                // Android returns the nearest cursor position, including the end of a link.
                if (text.getSpans(offset, offset, URLSpan::class.java).isEmpty()) return false
            }
            return super.onTouchEvent(view, text, event)
        }
    }

    private fun text(row: ReaderFeed.Item): CharSequence {
        val out = SpannableStringBuilder()
        when (row.kind) {
            "user" -> {
                append(out, "❯ ", StyleSpan(Typeface.BOLD), ForegroundColorSpan(color(R.color.accent)))
                out.append(row.text)
                if (box.seen.contains(row.id)) {
                    append(out, "  ✓✓", ForegroundColorSpan(color(R.color.good))) // sent from here, and the agent has it
                }
                return out
            }
            "local" -> {
                append(out, "❯ ", StyleSpan(Typeface.BOLD), ForegroundColorSpan(color(R.color.accent)))
                out.append(row.text).append("\n")
                val local = box.find(row.id) ?: return out
                val tint = when (local.state) {
                    Outbox.State.SENDING -> color(R.color.muted)
                    Outbox.State.ACCEPTED -> color(R.color.good)
                    Outbox.State.FAILED -> color(R.color.bad)
                }
                append(out, Outbox.mark(local, SystemClock.elapsedRealtime()), ForegroundColorSpan(tint), RelativeSizeSpan(0.85f))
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
            "result" -> "Step result"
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
