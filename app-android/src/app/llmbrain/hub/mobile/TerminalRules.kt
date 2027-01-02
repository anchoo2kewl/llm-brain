package app.llmbrain.hub.mobile

/**
 * The rules of the native terminal, without Android: test.sh tests them on the JVM.
 * The hub protocol is that of attach/wire.go and app-mac's Wire.swift: binary frames are terminal bytes both ways,
 * text frames are JSON control, and close code 4000 carries a reason to show.
 */
internal object TerminalRules {
    private val webPattern = Regex("https?://[^\\s<>\"'`]+", RegexOption.IGNORE_CASE)

    /** Exact text ranges and web targets, shared by the Reader and terminal tap handler. */
    fun webLinks(text: String): List<Pair<IntRange, String>> = webPattern.findAll(text).mapNotNull { match ->
        // One pass from the end: a full stop, a comma, and a bracket that the link did not open are not part of it.
        val extra = mapOf(')' to '(', ']' to '[', '}' to '{').mapValues { (close, open) ->
            match.value.count { it == close } - match.value.count { it == open }
        }.toMutableMap()
        val link = match.value.dropLastWhile { c ->
            val left = extra[c] ?: 0
            if (left > 0) extra[c] = left - 1
            c == '.' || c == ',' || left > 0
        }
        try {
            val uri = java.net.URI(link)
            if (uri.host.isNullOrEmpty() || uri.rawUserInfo != null) null else {
                val target = uri.scheme.lowercase() + link.substring(uri.scheme.length)
                (match.range.first until match.range.first + link.length) to target
            }
        } catch (_: java.net.URISyntaxException) { null }
    }.toList()

    fun wrappedRows(start: Int, end: Int, min: Int, max: Int, wraps: (Int) -> Boolean): IntRange {
        var first = start
        var last = end
        while (first > min && wraps(first - 1)) first--
        while (last < max && wraps(last)) last++
        return first..last
    }

    fun recentLinks(text: String): List<String> =
        webLinks(text.takeLast(32768)).asReversed().asSequence().map { it.second }.distinct().take(20).toList()

    fun webLink(text: String, offset: Int): String? = webLinks(text).firstOrNull { offset in it.first }?.second

    const val REASON_CODE = 4000

    /** `GET /terminals/{id}/status`. `hostLive` is null when the hub does not say. */
    class Status(val status: String, val error: String, val hostLive: Boolean?)

    /** What to do after the socket closed: show `message`, then reconnect after `waitMillis`, or stop when `ended`. */
    class Next(val message: String, val waitMillis: Long, val ended: Boolean)

    /** The port of attach/wire.go afterClose. `status` is null when the hub did not answer. */
    fun afterClose(code: Int, reason: String, status: Status?, tries: Int): Next {
        val why = if (code == REASON_CODE) reason else ""
        var backoff = tries.coerceIn(1, 10) * 1000L
        return when {
            status == null -> Next("The hub is unreachable. Retrying…", backoff, false)
            status.status == "starting" -> Next("Starting…", 1500, false)
            status.status != "live" -> {
                var message = why.ifEmpty { "The terminal has ${status.status}." }
                if (status.error.isNotEmpty()) {
                    message += " " + status.error
                }
                Next(message, 0, true)
            }
            status.hostLive == false -> Next("The machine is offline. Retrying…", backoff, false)
            why.isEmpty() || why == "detached" -> {
                if (tries == 0) {
                    backoff = 200
                }
                Next("Reconnecting…", backoff, false)
            }
            else -> Next("$why. Retrying…", backoff, false)
        }
    }

    /** `origin` is a hub origin from HubAddress.validate, for example http://127.0.0.1:8787. */
    fun socketUrl(origin: String, id: Long, cols: Int, rows: Int): String {
        // http becomes ws and https becomes wss.
        return "ws" + origin.removePrefix("http") + "/terminals/$id/ws?cols=$cols&rows=$rows"
    }

    fun statusPath(id: Long): String {
        return "/terminals/$id/status"
    }

    fun resizeFrame(cols: Int, rows: Int): String {
        return "{\"t\":\"resize\",\"cols\":$cols,\"rows\":$rows}"
    }

    class Grid(val cols: Int, val rows: Int) {
        override fun equals(other: Any?): Boolean {
            return other is Grid && other.cols == cols && other.rows == rows
        }

        override fun hashCode(): Int {
            return cols * 31 + rows
        }

        override fun toString(): String {
            return "${cols}x$rows"
        }
    }

    /** Termux's smallest grid: a view that has no size yet must not make an empty terminal. */
    const val MIN_CELLS = 4

    /**
     * The columns and rows that fit in a view, as Termux's TerminalView counts them. `firstRow` is the renderer's
     * line spacing plus the font ascent (a negative number), in pixels.
     */
    fun grid(widthPx: Int, heightPx: Int, cellWidth: Float, lineSpacing: Int, firstRow: Int): Grid {
        if (cellWidth <= 0f || lineSpacing <= 0) {
            return Grid(MIN_CELLS, MIN_CELLS)
        }
        val cols = (widthPx / cellWidth).toInt()
        val rows = (heightPx - firstRow) / lineSpacing
        return Grid(maxOf(MIN_CELLS, cols), maxOf(MIN_CELLS, rows))
    }

    /** The hub gets a resize only when the grid changed, and only for a view that has a size. */
    fun needsResize(sent: Grid?, now: Grid, widthPx: Int, heightPx: Int): Boolean {
        return widthPx > 0 && heightPx > 0 && now != sent
    }

    const val MIN_TEXT_SP = 8f
    const val MAX_TEXT_SP = 28f
    const val DEFAULT_TEXT_SP = 12f // the hub's terminal on a phone (termpane.js)

    fun textSize(sp: Float): Float {
        return if (sp.isNaN()) DEFAULT_TEXT_SP else sp.coerceIn(MIN_TEXT_SP, MAX_TEXT_SP)
    }

    /** A key of the key row. Ctrl has no bytes ([keyBytes] gives null): it changes the next typed key. */
    class Key(val name: String, val label: String, val spoken: String)

    /** The iPhone app's keys (TerminalInput.swift), with Ctrl after Esc. */
    val KEYS = listOf(
        Key("esc", "Esc", "Escape"), Key("ctrl", "Ctrl", "Control"), Key("up", "↑", "Up"), Key("down", "↓", "Down"),
        Key("enter", "⏎", "Enter"), Key("ctrlc", "⌃C", "Interrupt"), Key("tab", "Tab", "Tab"),
        Key("stab", "⇧Tab", "Shift Tab"), Key("left", "←", "Left"), Key("right", "→", "Right"),
        Key("ctrld", "⌃D", "Control D"),
    )

    /**
     * How many keys of the row fit `room` pixels, in order, with `gap` between them. All of them, or as many as
     * leave room for the More keys button (`more` wide). No key shows in part.
     */
    fun keysThatFit(widths: List<Int>, room: Int, gap: Int, more: Int): Int {
        if (widths.sum() + gap * maxOf(widths.size - 1, 0) <= room) {
            return widths.size
        }
        var used = 0
        var fit = 0
        while (fit < widths.size) {
            val next = used + (if (fit > 0) gap else 0) + widths[fit]
            if (next + gap + more > room) {
                break
            }
            used = next
            fit++
        }
        return fit
    }

    val REPLIES = listOf("1", "2", "3", "yes", "no", "continue")

    /**
     * The bytes of a named key. `appCursor`: the program asked for application cursor keys (DECCKM), so the arrows
     * send ESC O, as a real terminal does. Null for a name that is not a key.
     */
    fun keyBytes(name: String, appCursor: Boolean): String? {
        val arrow = if (appCursor) "\u001bO" else "\u001b["
        return when (name) {
            "esc" -> "\u001b"
            "tab" -> "\t"
            "stab" -> "\u001b[Z"
            "up" -> arrow + "A"
            "down" -> arrow + "B"
            "right" -> arrow + "C"
            "left" -> arrow + "D"
            "ctrlc" -> "\u0003"
            "ctrld" -> "\u0004"
            "enter" -> "\r"
            "backspace" -> "\u007f"
            "delete" -> "\u001b[3~"
            else -> null
        }
    }

    /** Control plus a key: a letter or @ [ \ ] ^ _ gives its control code; Ctrl+Space and Ctrl+? as terminals do. */
    fun control(c: Int): Int? {
        return when (c) {
            in 'a'.code..'z'.code -> c - 'a'.code + 1
            in '@'.code..'_'.code -> c - '@'.code
            ' '.code -> 0
            '?'.code -> 0x7f
            else -> null
        }
    }

    /**
     * A hardware key with no printable character (`c` 0, a control character such as Enter's \n, or a dead key)
     * goes through Termux's KeyHandler. Its table drops Alt on keys with a character (Space, keypad +).
     */
    fun usesKeyTable(c: Int): Boolean {
        return c == 0 || c < 0x20 || c == 0x7f
    }

    /**
     * A hardware key as the text to send. `accent`: a dead key before this key, 0 if none; `combined`:
     * KeyCharacterMap.getDeadChar of the two, 0 if they do not combine. Ctrl or Alt drops the accent. Null: no text.
     */
    fun keyText(c: Int, accent: Int, combined: Int, ctrl: Boolean, alt: Boolean): String? {
        if (c == 0) {
            return null
        }
        val control = if (ctrl) control(c) else null
        val text = when {
            control != null -> chars(control)
            accent == 0 || ctrl || alt -> chars(c) // Alt+b after a dead key is Alt+b
            combined != 0 -> chars(plainAccent(combined)) // dead ~ then Space: ASCII ~
            else -> chars(plainAccent(accent)) + chars(c)
        }
        return if (alt) "\u001b" + text else text
    }

    /**
     * A dead key `next` while the dead key `accent` waits (0: none). `combined`: KeyCharacterMap.getDeadChar of
     * the two. Gives the text to send now and the dead key that then waits. The same dead key twice types it once.
     */
    fun deadKey(accent: Int, next: Int, combined: Int): Pair<String, Int> {
        return when {
            accent == 0 -> Pair("", next)
            next == accent -> Pair(chars(plainAccent(if (combined != 0) combined else accent)), 0)
            combined != 0 -> Pair(chars(combined), 0)
            else -> Pair(chars(plainAccent(accent)), next)
        }
    }

    /**
     * Android gives a dead ^ ~ ` as the spacing letters U+02C6 U+02DC U+02CB. A terminal wants the ASCII
     * characters, and KeyCharacterMap.getDeadChar knows these too.
     */
    fun plainAccent(accent: Int): Int {
        return when (accent) {
            0x02C6 -> '^'.code
            0x02DC -> '~'.code
            0x02CB -> '`'.code
            else -> accent
        }
    }

    private fun chars(c: Int): String = String(Character.toChars(c))

    /** Text from the keyboard as the bytes a terminal sends: a new line is Enter (\r). */
    fun typed(text: CharSequence): String {
        return text.toString().replace("\r\n", "\r").replace('\n', '\r')
    }

    fun showsDraft(shell: Boolean, open: Boolean) = open && !shell

    /**
     * The input bar's text without control characters, so a pasted text cannot end the paste and run a command.
     * A long or multi-line text goes as one bracketed paste, so that a new line does not send early. Enter goes
     * later, alone (see SEND_ENTER_MILLIS). The same rule as the iPhone app's bhLink.send.
     */
    fun sendText(text: String): String {
        val clean = text.replace(Regex("\r\n?"), "\n").replace(Regex("[\\x00-\\x08\\x0b-\\x1f\\x7f-\\x9f]"), "")
        if (clean.length > 200 || clean.contains('\n')) {
            return "\u001b[200~" + clean.replace('\n', '\r') + "\u001b[201~"
        }
        return clean
    }

    /** The wait before the Enter that follows a text: else a CLI can take it as a part of the text. */
    const val SEND_ENTER_MILLIS = 150L

    /** A shell needs plain quotes and dashes, as on the iPhone (PhonePage.plainPunctuation). */
    fun plainPunctuation(text: String): String {
        return text.replace('“', '"').replace('”', '"').replace('‘', '\'').replace('’', '\'')
            .replace("—", "--").replace('–', '-')
    }

    /** What a vertical drag moves. */
    enum class Scroll { WHEEL, ARROWS, HISTORY }

    /**
     * The hub's tmux has the mouse on, so a drag becomes wheel reports, as a desktop sends. A full-screen program
     * without the mouse gets arrow keys. Else the drag moves the terminal's own history. Termux's rules.
     */
    fun scroll(mouseTracking: Boolean, alternateScreen: Boolean): Scroll {
        return when {
            mouseTracking -> Scroll.WHEEL
            alternateScreen -> Scroll.ARROWS
            else -> Scroll.HISTORY
        }
    }

    /** The drag in pixels for one step: tmux moves 5 lines for each wheel report (the iPhone script's rule). */
    fun stepPixels(mode: Scroll, lineSpacing: Int): Int {
        return lineSpacing * (if (mode == Scroll.WHEEL) 5 else 1)
    }

    /**
     * Whole steps in `rest` pixels of drag (down is positive: older lines), and what stays for the next move.
     * Returns (steps, rest).
     */
    fun steps(rest: Float, step: Int): Pair<Int, Float> {
        if (step <= 0) {
            return Pair(0, rest)
        }
        val n = (rest / step).toInt()
        return Pair(n, rest - n * step)
    }

    /** The top row of the screen after a move of `rows` (negative: older), inside the history. */
    fun topRow(top: Int, rows: Int, historyRows: Int): Int {
        return (top + rows).coerceIn(-historyRows, 0)
    }

    /**
     * The first selected column of `row`, or -1 when the row has no selection. `selection`: column and row of the
     * start, then of the end, start first (as HubTerminalView.ordered gives it).
     */
    fun selectionStart(row: Int, selection: IntArray?): Int {
        if (selection == null || row < selection[1] || row > selection[3]) {
            return -1
        }
        return if (row == selection[1]) selection[0] else 0
    }

    /** The last selected column of `row` (`columns` when the selection goes on), or -1 when the row has none. */
    fun selectionEnd(row: Int, selection: IntArray?, columns: Int): Int {
        if (selection == null || row < selection[1] || row > selection[3]) {
            return -1
        }
        return if (row == selection[3]) selection[2] else columns
    }

    /**
     * The top row after new output moved `moved` lines into the history. The live screen (0) stays live. A
     * scrolled-back view stays on the same lines, and stays inside the history also when ESC[3J cleared it
     * (else the next draw throws).
     */
    fun topRowAfterOutput(top: Int, moved: Int, historyRows: Int): Int {
        return topRow(top, if (top == 0) 0 else -moved, historyRows)
    }

    /**
     * Raise a foreground colour until it has at least `ratio` contrast on `background` (WCAG relative luminance),
     * as xterm's minimumContrastRatio does. Colours are 0xRRGGBB, alpha is kept.
     */
    fun minimumContrast(colour: Int, background: Int, ratio: Double): Int {
        var c = colour
        for (step in 0 until 20) {
            if (contrast(c, background) >= ratio) {
                return c
            }
            // Move 10% of the way to white each time.
            val r = (c shr 16) and 0xff
            val g = (c shr 8) and 0xff
            val b = c and 0xff
            c = (c and 0xff000000.toInt()) or (lift(r) shl 16) or (lift(g) shl 8) or lift(b)
        }
        return c
    }

    private fun lift(v: Int): Int {
        return minOf(255, v + maxOf(1, (255 - v + 9) / 10))
    }

    fun contrast(a: Int, b: Int): Double {
        val la = luminance(a)
        val lb = luminance(b)
        return (maxOf(la, lb) + 0.05) / (minOf(la, lb) + 0.05)
    }

    private fun luminance(c: Int): Double {
        fun channel(v: Int): Double {
            val s = v / 255.0
            return if (s <= 0.03928) s / 12.92 else Math.pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((c shr 16) and 0xff) + 0.7152 * channel((c shr 8) and 0xff) + 0.0722 * channel(c and 0xff)
    }
}

/**
 * The CLI marks that the terminal font does not have: Android draws them as colour emoji or as empty boxes. Each gets
 * a plain mark of the same width, of three bytes too. A mark can come in two parts, so its start waits for the rest.
 */
internal class PlainSymbols {
    private var held = ByteArray(0)

    fun next(data: ByteArray): ByteArray {
        val all = held + data
        val n = all.size
        val keep = when {
            n >= 1 && all[n - 1] == E2 -> 1
            n >= 2 && all[n - 2] == E2 && all[n - 1] == MARK -> 2
            else -> 0
        }
        held = all.copyOfRange(n - keep, n)
        for (i in 0 until n - keep - 2) {
            if (all[i] == E2 && all[i + 1] == MARK) {
                val plain = when (all[i + 2]) {
                    0xBA.toByte() -> "●" // ⏺
                    0xB5.toByte() -> "▸" // ⏵
                    0xB8.toByte() -> "‖" // ⏸
                    0xB9.toByte() -> "■" // ⏹
                    else -> continue
                }
                plain.toByteArray().copyInto(all, i)
            }
        }
        return all.copyOf(n - keep)
    }

    private companion object {
        const val E2 = 0xE2.toByte()
        const val MARK = 0x8F.toByte()
    }
}
