package app.llmbrain.hub.mobile

import java.util.regex.Pattern

/**
 * The Reader's data. First `GET /api/sessions/{id}/messages?after=N` (JSON, hub 0.1.25 and later). A hub
 * without it answers 404, and the Reader then reads the chat view, `GET /sessions/{id}/more?view=chat&after=N`,
 * as HTML. With after=0 the hub sends the newest 400 messages, then only the ones after the last id. The same rules as
 * the iPhone app's ReaderFeed.swift. It needs only the JDK and the Kotlin standard library, so test.sh can run it.
 */
internal object ReaderFeed {
    /** One row: user, assistant, tool, result, thinking or context. */
    class Item(
        val id: Long,
        val kind: String,
        /** The prompt, answer, thinking or context; a tool call's input; a result's output. */
        val text: String,
    ) {
        var tool = ""
        var output: String? = null
        var failed = false

        /** The tool call that a result answers. Only the JSON route gives it. */
        var useId = ""

        /** An answer as blocks, made when the page is read. */
        var blocks: List<Block> = ArrayList()
    }

    /** A Markdown block: text, heading or code. */
    class Block(val kind: String, val text: String) {
        override fun toString(): String {
            return "$kind:$text"
        }
    }

    private val HEAD = Pattern.compile("^(\\w+) k-(\\w+)( meta)?\" id=\"m(\\d+)\"")
    private val NAME = Pattern.compile("<span class=\"tname\">(.*?)</span>", Pattern.DOTALL)
    private val INPUT = Pattern.compile("<div class=\"lbl\">input</div><pre>(.*?)</pre>", Pattern.DOTALL)
    private val FOLDED =
        Pattern.compile("<div class=\"lbl\" id=\"m\\d+\">(\\w+)</div><pre class=\"(\\w*)\">(.*?)</pre>", Pattern.DOTALL)
    private val RESULT = Pattern.compile("<pre class=\"(\\w*)\">(.*?)</pre>", Pattern.DOTALL)
    private val TEXT = Pattern.compile("<div class=\"txt(?: clamp)?\">(.*?)</div>", Pattern.DOTALL)
    private val HEADING = Pattern.compile("^#{1,6}\\s+(.+)$")
    private val NAMED = mapOf(
        "lt" to "<",
        "gt" to ">",
        "amp" to "&",
        "quot" to "\"",
        "apos" to "'",
        "nbsp" to "\u00A0",
    )

    fun path(session: Long, after: Long): String {
        return "/sessions/$session/more?view=chat&after=$after"
    }

    fun jsonPath(session: Long, after: Long): String {
        return "/api/sessions/$session/messages?after=$after"
    }

    /** A hub that does not have the JSON route. */
    fun lacksJson(status: Int): Boolean {
        return status == 404 || status == 405
    }

    /** One message of the JSON route, with the same rules as the hub's chat template. */
    fun fromMessage(
        id: Long, role: String, kind: String, meta: Boolean, text: String, toolName: String, useId: String,
        toolInput: String, isError: Boolean,
    ): Item {
        when (kind) {
            "tool_use" -> {
                val row = Item(id, "tool", toolInput)
                row.tool = if (toolName.isEmpty()) "tool" else toolName
                row.useId = useId
                return row
            }
            "tool_result" -> {
                val row = Item(id, "result", text)
                row.failed = isError
                row.useId = useId
                return row
            }
            "thinking" -> return Item(id, "thinking", text)
            else -> {
                if (meta) {
                    return Item(id, "context", text)
                }
                if (role == "user") {
                    return Item(id, "user", text)
                }
                val row = Item(id, "assistant", text)
                row.blocks = blocks(text)
                return row
            }
        }
    }

    /** The rows of one page. The hub escapes all text, so a message's start cannot occur in its text. */
    fun parse(html: String): List<Item> {
        val out = ArrayList<Item>()
        val parts = html.split("<div class=\"msg ")
        for (i in 1 until parts.size) {
            val row = item(parts[i])
            if (row != null) {
                out.add(row)
            }
        }
        return out
    }

    private fun item(part: String): Item? {
        val head = HEAD.matcher(part)
        if (!head.find()) {
            return null
        }
        val role = head.group(1)
        val kind = head.group(2)
        val meta = head.group(3) != null
        val id = try {
            head.group(4)!!.toLong()
        } catch (e: NumberFormatException) {
            return null // an id too large for a long
        }
        when (kind) {
            "tool_use" -> {
                val row = Item(id, "tool", group(INPUT, part, 1))
                val name = NAME.matcher(part)
                row.tool = if (name.find()) unescape(name.group(1)!!) else "tool"
                val folded = FOLDED.matcher(part)
                if (folded.find()) {
                    row.output = unescape(folded.group(3)!!)
                    row.failed = folded.group(1) == "error"
                }
                return row
            }
            "tool_result" -> {
                val result = RESULT.matcher(part)
                if (!result.find()) {
                    return null
                }
                val row = Item(id, "result", unescape(result.group(2)!!))
                row.failed = result.group(1) == "err"
                return row
            }
            else -> {
                val text = group(TEXT, part, 1)
                if (kind == "thinking") {
                    return Item(id, "thinking", text)
                }
                if (meta) {
                    return Item(id, "context", text)
                }
                if (role == "user") {
                    return Item(id, "user", text)
                }
                val row = Item(id, "assistant", text)
                row.blocks = blocks(text)
                return row
            }
        }
    }

    private fun group(pattern: Pattern, text: String, group: Int): String {
        val m = pattern.matcher(text)
        return if (m.find()) unescape(m.group(group)!!) else ""
    }

    /** Go's html/template writes &lt; &gt; &amp; and numeric forms such as &#34; &#39; &#43;. */
    fun unescape(text: String): String {
        if (text.indexOf('&') < 0) {
            return text
        }
        val out = StringBuilder(text.length)
        var i = 0
        while (i < text.length) {
            val c = text[i]
            val semi = if (c == '&') text.indexOf(';', i) else -1
            if (semi > i && semi - i <= 10) {
                val name = text.substring(i + 1, semi)
                val value = try {
                    if (name.startsWith("#x") || name.startsWith("#X")) {
                        String(Character.toChars(Integer.parseInt(name.substring(2), 16)))
                    } else if (name.startsWith("#")) {
                        String(Character.toChars(Integer.parseInt(name.substring(1))))
                    } else {
                        NAMED[name]
                    }
                } catch (e: IllegalArgumentException) {
                    null // not a number, or not a character
                }
                if (value != null) {
                    out.append(value)
                    i = semi + 1
                    continue
                }
            }
            out.append(c)
            i++
        }
        return out.toString()
    }

    /** Markdown as blocks: fenced code, headings, and text. The view renders the marks inside a text block. */
    fun blocks(markdown: String): List<Block> {
        val out = ArrayList<Block>()
        val text = ArrayList<String>()
        var code: MutableList<String>? = null
        for (line in markdown.split("\n")) {
            // Java's trim: it removes only the characters up to U+0020.
            val bare = line.trim { it <= ' ' }
            if (bare.startsWith("```")) {
                if (code != null) {
                    out.add(Block("code", code.joinToString("\n")))
                    code = null
                } else {
                    flush(out, text)
                    code = ArrayList()
                }
            } else if (code != null) {
                code.add(line)
            } else {
                val heading = HEADING.matcher(bare)
                if (heading.find()) {
                    flush(out, text)
                    out.add(Block("heading", heading.group(1)!!))
                } else {
                    text.add(line)
                }
            }
        }
        if (code != null) {
            out.add(Block("code", code.joinToString("\n"))) // an answer still being written
        }
        flush(out, text)
        return out
    }

    private fun flush(out: MutableList<Block>, text: MutableList<String>) {
        val joined = text.joinToString("\n").replace(Regex("^\n+|\n+$"), "")
        if (joined.isNotEmpty()) {
            out.add(Block("text", joined))
        }
        text.clear()
    }

    /** Bold and code marks inside a text block, as parts: {"b"|"code"|"", text}. */
    fun inline(text: String): List<Array<String>> {
        val out = ArrayList<Array<String>>()
        val m = Pattern.compile("\\*\\*(.+?)\\*\\*|`([^`\n]+)`").matcher(text)
        var at = 0
        while (m.find()) {
            if (m.start() > at) {
                out.add(arrayOf("", text.substring(at, m.start())))
            }
            out.add(if (m.group(1) != null) arrayOf("b", m.group(1)) else arrayOf("code", m.group(2)))
            at = m.end()
        }
        if (at < text.length) {
            out.add(arrayOf("", text.substring(at)))
        }
        return out
    }

    private val ARG_KEYS = arrayOf("command", "file_path", "path", "pattern", "url", "query", "description", "prompt")

    /** A tool call on one line, as the CLI shows it: Bash(git status), Read(main.go). */
    fun toolLine(row: Item): String {
        var arg = row.text
        // Java's trim: it removes only the characters up to U+0020.
        if (row.text.trim { it <= ' ' }.startsWith("{")) {
            arg = ""
            for (key in ARG_KEYS) {
                val value = stringValue(row.text, key)
                if (!value.isNullOrEmpty()) {
                    arg = jsonText(value)
                    break
                }
            }
        }
        arg = arg.trim { it <= ' ' }.replace(Regex("\\s+"), " ")
        if (arg.codePointCount(0, arg.length) > 120) {
            arg = arg.substring(0, arg.offsetByCodePoints(0, 119)) + "…"
        }
        return if (arg.isEmpty()) row.tool else row.tool + "(" + arg + ")"
    }

    /**
     * The raw inside of the first string value of `"key"`, or null. A loop, not a regex: Java's regex engine
     * recurses for each repeat and overflows the stack on a long value.
     */
    fun stringValue(json: String, key: String): String? {
        val name = "\"" + key + "\""
        var at = json.indexOf(name)
        while (at >= 0) {
            var i = skipSpace(json, at + name.length)
            if (i < json.length && json[i] == ':') {
                i = skipSpace(json, i + 1)
                if (i < json.length && json[i] == '"') {
                    var j = i + 1
                    while (j < json.length) {
                        val c = json[j]
                        if (c == '\\') {
                            j++
                        } else if (c == '"') {
                            return json.substring(i + 1, j)
                        }
                        j++
                    }
                    return null
                }
            }
            at = json.indexOf(name, at + 1)
        }
        return null
    }

    private fun skipSpace(text: String, start: Int): Int {
        var i = start
        while (i < text.length && Character.isWhitespace(text[i])) {
            i++
        }
        return i
    }

    /** The text of a JSON string's inside. */
    private fun jsonText(s: String): String {
        val out = StringBuilder()
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (c != '\\' || i + 1 >= s.length) {
                out.append(c)
                i++
                continue
            }
            val e = s[++i]
            when (e) {
                'n' -> out.append('\n')
                't' -> out.append('\t')
                'r' -> out.append('\r')
                'u' -> {
                    val code = if (i + 4 < s.length) {
                        try {
                            Integer.parseInt(s.substring(i + 1, i + 5), 16)
                        } catch (ignored: NumberFormatException) {
                            null // keep the text as it is
                        }
                    } else {
                        null
                    }
                    if (code != null) {
                        out.append(code.toChar())
                        i += 4
                    } else {
                        out.append(e)
                    }
                }
                else -> out.append(e)
            }
            i++
        }
        return out.toString()
    }

    /**
     * New rows go after the old ones. A row that is there already stays as it is. A result with its tool call's id
     * goes into that call's row, also when the call came on an earlier page.
     */
    fun merged(old: List<Item>, fresh: List<Item>): List<Item> {
        val out = ArrayList(old)
        val last = if (old.isEmpty()) 0 else old[old.size - 1].id
        for (row in fresh) {
            if (row.id <= last) {
                continue
            }
            val call = if (row.kind == "result" && row.useId.isNotEmpty()) callOf(out, row.useId) else null
            if (call == null) {
                out.add(row)
            } else if (call.output == null) {
                call.output = row.text
                call.failed = row.failed
            } // else: the same result again (a page asked twice); the call has it already
        }
        return out
    }

    private fun callOf(rows: List<Item>, useId: String): Item? {
        for (i in rows.indices.reversed()) {
            val row = rows[i]
            if (row.kind == "tool" && row.useId == useId) {
                return row
            }
        }
        return null
    }

    /** Milliseconds to the next ask: soon while the agent writes, less often for a conversation that has stopped. */
    fun pollDelay(live: Boolean): Long {
        return if (live) 2000 else 10000
    }

    /** Every 15th ask (30 s while live) looks for a new transcript of the terminal, as after a /clear. */
    fun recheckSession(polls: Int): Boolean {
        return polls > 0 && polls % 15 == 0
    }

    /**
     * The transcript to read after a check of /api/terminals. A terminal that ended has no session_id there: the
     * Reader keeps the one it reads. Only another transcript (a /clear) replaces it.
     */
    fun transcriptAfterCheck(current: Long, found: Long): Long {
        return if (found > 0) found else current
    }

    /**
     * The same terminal page with view=term, or null when [url] is no terminal page or has view=term already. The
     * hub's hub_view cookie can show a terminal link as Chat; the app's Terminal must be the CLI view.
     */
    fun termViewUrl(url: String): String? {
        val hash = url.indexOf('#')
        val fragment = if (hash >= 0) url.substring(hash) else ""
        val base = if (hash >= 0) url.substring(0, hash) else url
        val mark = base.indexOf('?')
        val front = if (mark >= 0) base.substring(0, mark) else base
        val query = if (mark >= 0) base.substring(mark + 1) else ""
        val scheme = front.indexOf("://")
        val slash = if (scheme >= 0) front.indexOf('/', scheme + 3) else -1
        if (slash < 0 || terminalOf(front.substring(slash)) == 0L) {
            return null
        }
        val parts = query.split('&').filter { it.isNotEmpty() }
        if (parts.contains("view=term")) {
            return null
        }
        val kept = parts.filter { !it.startsWith("view=") } + "view=term"
        return front + "?" + kept.joinToString("&") + fragment
    }

    /** The terminal on a page: /terminals/N, else 0. */
    fun terminalOf(path: String?): Long {
        val m = Pattern.compile("^/terminals/(\\d{1,18})$").matcher(path ?: "")
        return if (m.find()) m.group(1)!!.toLong() else 0
    }
}
