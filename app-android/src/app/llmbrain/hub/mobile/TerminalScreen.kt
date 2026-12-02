package app.llmbrain.hub.mobile

import android.app.Activity
import android.text.InputType
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.TextView
import java.nio.charset.StandardCharsets

/**
 * One hub terminal, native: a status line, the terminal, the key row and the input bar, as the iPhone app's
 * TerminalInput. [start] and [stop] follow the activity: the socket is open only while the app is on the screen.
 * A fold or unfold only changes the size: the terminal sends a resize, and keeps its connection.
 */
internal class TerminalScreen(
    private val activity: Activity,
    origin: () -> String?,
    val terminal: Long,
    shell: Boolean,
    draft: String,
) : LinearLayout(activity), HubTerminalView.Client, TerminalLink.Listener {
    private val note: TextView
    private val meterLine: TextView
    private val view: HubTerminalView
    private val field: EditText
    private val ctrlKey: TextView
    private val link = TerminalLink(origin, terminal, this)
    private var grid: TerminalRules.Grid? = null // the last grid of the view
    private var sent: TerminalRules.Grid? = null // the last grid the hub got
    private var wanted = false
    private var ended = false
    private var pendingEnter: Runnable? = null

    init {
        orientation = VERTICAL
        setBackgroundColor(Look.color(activity, R.color.terminal))
        note = Look.text(activity, "", 13f, R.color.waiting, false)
        note.setPadding(Look.dp(activity, 12), Look.dp(activity, 6), Look.dp(activity, 12), Look.dp(activity, 6))
        note.visibility = GONE
        addView(note)
        view = HubTerminalView(activity, this)
        addView(view, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        // More > Scroll speed: one line under the terminal, as on the iPhone.
        meterLine = Look.text(activity, "", 11f, R.color.muted, false)
        meterLine.setPadding(Look.dp(activity, 8), Look.dp(activity, 2), Look.dp(activity, 8), Look.dp(activity, 2))
        meterLine.maxLines = 2
        meterLine.visibility = GONE
        addView(meterLine)
        view.meterChanged = { line ->
            meterLine.text = line ?: ""
            meterLine.contentDescription = if (line == null) null else "Scroll speed: $line"
            meterLine.visibility = if (line == null) GONE else VISIBLE
        }

        // The key row: 48 dp keys with 8 dp between them. It scrolls sideways on a narrow screen.
        val keys = LinearLayout(activity)
        keys.setPadding(Look.dp(activity, 8), Look.dp(activity, 6), 0, Look.dp(activity, 2))
        var ctrl: TextView? = null
        for (key in TerminalRules.KEYS) {
            val button = cap(key.label)
            button.contentDescription = key.spoken
            button.setOnClickListener { press(key.name) }
            if (key.name == "ctrl") {
                ctrl = button
            }
            val spaced = LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, Look.dp(activity, 48))
            spaced.rightMargin = Look.dp(activity, 8)
            keys.addView(button, spaced)
        }
        ctrlKey = ctrl!!
        val row = HorizontalScrollView(activity)
        row.isHorizontalScrollBarEnabled = false
        // A fade at the edge shows that more keys are there.
        row.isHorizontalFadingEdgeEnabled = true
        row.setFadingEdgeLength(Look.dp(activity, 40))
        row.addView(keys)
        addView(row)

        // The input bar: hide the keyboard, quick replies, the text, and send.
        val bar = LinearLayout(activity)
        bar.gravity = Gravity.CENTER_VERTICAL
        bar.setPadding(Look.dp(activity, 8), Look.dp(activity, 4), Look.dp(activity, 8), Look.dp(activity, 6))
        val hide = Look.icon(activity, R.drawable.ic_keyboard_hide, "Hide the keyboard")
        hide.setOnClickListener { hideKeyboard() }
        val replies = Look.icon(activity, R.drawable.ic_bolt, "Quick replies")
        replies.setOnClickListener { showReplies(it) }
        field = EditText(activity)
        field.setHintTextColor(Look.color(activity, R.color.muted))
        field.setTextColor(Look.color(activity, R.color.text))
        field.typeface = Look.font(activity, false)
        field.textSize = 15f
        field.minHeight = Look.dp(activity, 48)
        field.setPadding(Look.dp(activity, 12), Look.dp(activity, 8), Look.dp(activity, 12), Look.dp(activity, 8))
        field.background = Look.pressable(activity, Look.color(activity, R.color.card))
        field.setOnEditorActionListener { _, _, event ->
            // A shell's Enter sends. A hardware Enter comes twice, down and up: send once.
            if (this.shell && (event == null || event.action == KeyEvent.ACTION_DOWN)) {
                submit()
            }
            this.shell
        }
        field.setText(draft)
        val send = Look.icon(activity, R.drawable.ic_send, "Send")
        send.background = Look.pressable(activity, Look.color(activity, R.color.accent))
        send.setOnClickListener { submit() }
        bar.addView(hide)
        val gap = { LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).also { it.leftMargin = Look.dp(activity, 8) } }
        bar.addView(replies, gap())
        val wide = LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        wide.leftMargin = Look.dp(activity, 8)
        bar.addView(field, wide)
        bar.addView(send, gap())
        addView(bar)
    }

    private fun cap(label: String): TextView {
        val view = Look.text(activity, label, 15f, R.color.text, true)
        view.gravity = Gravity.CENTER
        view.minWidth = Look.dp(activity, 48)
        view.setPadding(Look.dp(activity, 10), 0, Look.dp(activity, 10), 0)
        view.background = Look.pressable(activity, Look.color(activity, R.color.card))
        view.isClickable = true
        view.isFocusable = false // the keyboard stays on the terminal or the field
        return view
    }

    /** A shell gets a one-line field whose Enter sends; an agent gets up to 5 lines. The session list can say late. */
    var shell = false
        set(value) {
            if (field != value) { // a new input type restarts the keyboard: only on a change
                field = value
                applyShell()
            }
        }

    init {
        if (shell) this.shell = true else applyShell()
    }

    private fun applyShell() {
        if (shell) {
            // A shell needs its text without changes by the keyboard, and Enter runs the command.
            field.hint = "Command"
            field.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            field.imeOptions = EditorInfo.IME_ACTION_SEND
            field.setSingleLine(true)
        } else {
            // A message to an agent can have many lines: the field shows up to 5, and the button sends it.
            field.hint = "Message"
            field.setSingleLine(false)
            field.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            field.imeOptions = EditorInfo.IME_ACTION_NONE
            field.maxLines = 5
        }
    }

    /** More > Scroll speed (on or off). */
    fun toggleMeter() {
        view.metering = !view.metering
    }

    /** The unsent text of the input bar. */
    fun draft(): String {
        return field.text.toString()
    }

    /** An answer wants typed text: the input box gets the focus and the keyboard. */
    fun typeAnswer() {
        field.requestFocus()
        activity.getSystemService(InputMethodManager::class.java)?.showSoftInput(field, 0)
    }

    /** Attach to the hub. The first connect waits for the view's size: the hub needs the grid. */
    fun start() {
        wanted = true
        if (ended) {
            return
        }
        grid?.let {
            sent = it
            link.start(it)
        }
    }

    fun stop() {
        wanted = false
        // A text that went out gets its Enter now, before the socket closes: else a resend would type it twice.
        pendingEnter?.let {
            removeCallbacks(it)
            it.run()
        }
        view.metering = false // its frame callback must not run while the app is away
        link.stop()
    }

    /** Reload, or a new hub address: attach again (tmux draws the screen again). Not while stopped: start does it. */
    fun reload() {
        if (ended) {
            ended = false
            say("")
        }
        // Without a grid the first layout starts the link.
        if (wanted && grid != null) {
            link.reconnect()
        }
    }

    // HubTerminalView.Client

    override fun write(bytes: ByteArray, typed: Boolean) {
        if (!link.send(bytes) && typed) {
            refuse("Key not sent: the terminal is not connected.")
            keyRefused = true
        }
    }

    override fun gridChanged(grid: TerminalRules.Grid, final: Boolean) {
        val first = this.grid == null
        this.grid = grid
        if (!final || !wanted) {
            return
        }
        if (first) {
            sent = grid
            link.start(grid)
        } else if (TerminalRules.needsResize(sent, grid, view.width, view.height)) {
            sent = grid
            link.resize(grid)
        }
    }

    override fun ctrlChanged(on: Boolean) {
        ctrlKey.background = Look.pressable(activity, Look.color(activity, if (on) R.color.selected else R.color.card))
    }

    // TerminalLink.Listener

    override fun bytes(data: ByteArray) {
        view.feed(data)
    }

    override fun connected() {
        if (keyRefused) {
            keyRefused = false // the terminal is connected again: the note is old
            say("")
        }
    }

    override fun note(text: String) {
        note.setTextColor(Look.color(activity, R.color.waiting))
        say(text)
    }

    override fun ended(text: String) {
        ended = true
        note.setTextColor(Look.color(activity, R.color.bad))
        say(text)
    }

    // The keys and the input bar.

    private fun press(name: String) {
        view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
        // An interrupt or Escape cancels a send: its Enter must not follow.
        if (name == "ctrlc" || name == "esc") {
            if (cancelEnter()) {
                refuse("Not sent. Your text is still here. Check the terminal before you send it again.")
            }
        }
        view.key(name)
    }

    private fun submit() {
        val raw = field.text.toString()
        deliver(if (shell) TerminalRules.plainPunctuation(raw) else raw, raw)
    }

    /**
     * The text, then Enter 150 ms later. `typed`: the field's text to clear when the Enter went, or null for a
     * quick reply. One send at a time: two texts must not join.
     */
    private fun deliver(text: String, typed: String?) {
        if (pendingEnter != null) {
            return
        }
        val body = TerminalRules.sendText(text)
        if (body.isNotEmpty() && !link.send(body.toByteArray(StandardCharsets.UTF_8))) {
            refuse("Not sent. Your text is still here. Check the terminal before you send it again.")
            keyRefused = true // nothing went: the note is old when the terminal connects
            return
        }
        val enter = Runnable {
            pendingEnter = null
            if (link.send(ENTER)) {
                if (typed != null && field.text.toString() == typed) {
                    field.setText("") // the person can type on while the text goes
                }
                say("")
            } else {
                refuse("Not sent. Your text is still here. Check the terminal before you send it again.")
            }
        }
        pendingEnter = enter
        postDelayed(enter, if (body.isEmpty()) 0 else TerminalRules.SEND_ENTER_MILLIS)
    }

    private fun cancelEnter(): Boolean {
        val enter = pendingEnter ?: return false
        removeCallbacks(enter)
        pendingEnter = null
        return true
    }

    private fun showReplies(anchor: View) {
        val menu = PopupMenu(activity, anchor)
        for ((i, reply) in TerminalRules.REPLIES.withIndex()) {
            menu.menu.add(0, i, i, reply)
        }
        menu.setOnMenuItemClickListener { item ->
            TerminalRules.REPLIES.getOrNull(item.itemId)?.let { deliver(it, null) }
            true
        }
        menu.show()
    }

    private fun hideKeyboard() {
        activity.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(windowToken, 0)
        view.clearFocus()
        field.clearFocus()
    }

    /** The note says a key or a text did not go at all; the next connect clears it. */
    private var keyRefused = false

    private fun refuse(text: String) {
        note.setTextColor(Look.color(activity, R.color.waiting))
        say(text)
        announceForAccessibility(text)
    }

    private fun say(text: String) {
        note.text = text
        note.visibility = if (text.isEmpty()) GONE else VISIBLE
    }

    private companion object {
        val ENTER = byteArrayOf('\r'.code.toByte())
    }
}
