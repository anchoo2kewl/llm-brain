package app.llmbrain.hub.mobile

import java.time.OffsetDateTime
import java.time.format.DateTimeParseException

/**
 * One terminal from `GET /api/terminals` (app-mac Models.swift `Terminal`), with only the fields that the phone
 * shows. Times are seconds since 1970, 0 when the hub sends none.
 */
class Session(
    val id: Long,
    val title: String,
    val host: String,
    val cli: String,
    val provider: String,
    val cwd: String,
    val status: String,
    val state: String,
    val ask: String,
    val askKind: String,
    /** The hub's own flag. Null from an older hub. */
    val needsOwner: Boolean?,
    val sessionId: Long,
    val profile: String,
    val model: String,
    val branch: String,
    /** The newest of last activity, last input and update: the list order. */
    val recent: Long,
    /** Since when it waits for the owner, else since when it is in its state. */
    val waitingSince: Long,
    /** The question's input: "choice", "yesno", else "" (unknown: the text box only). */
    val askInput: String = "",
    val choices: List<Choice> = emptyList(),
    val openedAs: String? = null,
)

/**
 * One answer of a question menu (hub `choices[]`). `keys`: what to press, one digit each. `text`: the CLI then
 * wants typed text (Claude's "Type something.").
 */
class Choice(val key: String, val keys: List<String>, val label: String, val detail: String, val text: Boolean)

/**
 * The open sessions in the groups that the first screen shows, and the other screen rules. The same rules as the
 * iPhone app (SessionBoard.swift and the Mac's SessionInfo.swift). Pure Kotlin, so test.sh can run it.
 */
internal object SessionBoard {
    /** From this window width the list and the session show side by side. Layout is by width, never by device. */
    const val WIDE_DP = 600

    /** The list's width in the wide layout, as on the iPad. */
    const val LIST_DP = 360

    fun wide(widthDp: Int): Boolean {
        return widthDp >= WIDE_DP
    }

    /** One row of the list: a group heading or a session. */
    sealed class Row {
        class Heading(val text: String, val tone: Tone) : Row()
        class Item(val session: Session, val asks: Boolean) : Row()
    }

    enum class Tone { ACCENT, GOOD, WAITING, BLOCKED, BAD, MUTED }

    fun canRestart(s: Session): Boolean = s.status == "live" && !isShell(s) && s.openedAs == null

    fun isOpen(s: Session): Boolean {
        return s.status == "live" || s.status == "starting"
    }

    /** It waits for the owner: a question or a permission prompt. A finished turn or an error is a report. */
    fun needsYou(s: Session): Boolean {
        return s.needsOwner ?: (s.state == "blocked" || (s.state == "waiting" && s.askKind == "question"))
    }

    /** Needs you (the longest wait first), then Working, then Quiet (most recent first). Open sessions only. */
    fun rows(all: List<Session>): List<Row> {
        val open = all.filter { isOpen(it) }
        // A wait with no known start goes last, not first.
        val needs = open.filter { needsYou(it) }
            .sortedWith(compareBy<Session>({ if (it.waitingSince > 0) it.waitingSince else Long.MAX_VALUE }, { it.id }))
        val recentFirst = compareByDescending<Session> { it.recent }.thenByDescending { it.id }
        val rest = open.filter { !needsYou(it) }
        val working = rest.filter { it.state == "working" }.sortedWith(recentFirst)
        val quiet = rest.filter { it.state != "working" }.sortedWith(recentFirst)
        val out = ArrayList<Row>()
        group(out, "Needs you", Tone.WAITING, needs, true)
        group(out, "Working", Tone.MUTED, working, false)
        group(out, "Quiet", Tone.MUTED, quiet, false)
        return out
    }

    private fun group(out: MutableList<Row>, name: String, tone: Tone, sessions: List<Session>, asks: Boolean) {
        if (sessions.isEmpty()) {
            return
        }
        out.add(Row.Heading("$name (${sessions.size})", tone))
        for (s in sessions) {
            out.add(Row.Item(s, asks))
        }
    }

    /** Each open session once, in the order of the list: for the switch menu. */
    fun everything(all: List<Session>): List<Session> {
        return rows(all).mapNotNull { (it as? Row.Item)?.session }
    }

    fun stateLabel(s: Session): String {
        if (s.status == "ended" || s.status == "failed") {
            return "Ended"
        }
        if (needsYou(s)) {
            return "Waiting for you"
        }
        return when (s.state) {
            "working" -> "Working"
            "waiting" -> if (s.askKind == "done") "Finished its turn" else if (s.askKind == "error") "Stopped on an error" else "Waiting"
            "blocked" -> "Blocked"
            "idle" -> "Idle"
            "ended" -> "Ended"
            else -> "Unknown"
        }
    }

    fun tone(s: Session): Tone {
        if (s.status == "ended" || s.status == "failed") {
            return Tone.MUTED
        }
        if (needsYou(s)) {
            return Tone.WAITING
        }
        return when (s.state) {
            "working" -> Tone.ACCENT
            "waiting" -> if (s.askKind == "error") Tone.BAD else Tone.GOOD
            "blocked" -> Tone.BLOCKED
            else -> Tone.MUTED
        }
    }

    /** The state and for how long: "Working 25m". */
    fun statusLine(s: Session, now: Long): String {
        val since = s.waitingSince
        return if (since <= 0 || now < since) stateLabel(s) else stateLabel(s) + " " + duration(now - since)
    }

    fun duration(seconds: Long): String {
        return when {
            seconds < 60 -> "<1m"
            seconds < 3600 -> "${seconds / 60}m"
            seconds < 86400 -> "${seconds / 3600}h"
            else -> "${seconds / 86400}d"
        }
    }

    /** The CLI as a short mark (CC, CX, AG, >_), the same as the Mac and iPhone rows. */
    fun mark(s: Session): String {
        return when (cliName(s)) {
            "claude", "claude code" -> "CC"
            "codex" -> "CX"
            "antigravity" -> "AG"
            else -> ">_"
        }
    }

    fun tool(s: Session): String {
        return when (cliName(s)) {
            "claude", "claude code" -> "Claude Code"
            "codex" -> "Codex"
            "antigravity" -> "Antigravity"
            "shell" -> "Shell"
            else -> one(if (s.cli.isEmpty()) s.provider else s.cli)
        }
    }

    private fun cliName(s: Session): String {
        return cliName(s.provider, s.cli)
    }

    private fun cliName(provider: String, cli: String): String {
        return (if (provider.isEmpty()) cli else provider).lowercase()
    }

    /** A plain shell, not an agent CLI: it has no transcript. */
    fun isShell(provider: String, cli: String): Boolean {
        return cliName(provider, cli) == "shell"
    }

    fun isShell(s: Session): Boolean {
        return isShell(s.provider, s.cli)
    }

    /** The first line of the title, else the CLI's name. */
    fun title(s: Session): String {
        val first = s.title.split('\n').map { one(it) }.firstOrNull { it.isNotEmpty() } ?: ""
        return first.ifEmpty { tool(s) }
    }

    /** Account, CLI and model, the parts that exist. */
    fun meta(s: Session): String {
        return listOf(one(s.profile), tool(s), one(s.model)).filter { it.isNotEmpty() }.joinToString(" · ")
    }

    /** The last folder of the working directory, and the branch when it is not the default. */
    fun folder(s: Session): String {
        val last = s.cwd.trimEnd('/').substringAfterLast('/')
        val dir = if (s.cwd.isNotEmpty() && s.cwd.trim('/').isEmpty()) "/" else if (s.cwd == "~" || last.isEmpty()) "~" else last
        val b = s.branch
        return if (b.isEmpty() || b == "HEAD" || b == "main" || b == "master") dir else "$dir · $b"
    }

    /** What an agent asks, as plain text: no Markdown marks, and without the hub's note. */
    fun plainAsk(ask: String): String {
        var text = ask.replace("**", "").replace("`", "")
        val note = "Terminal notification (verify the screen before answering): "
        if (text.startsWith(note)) {
            text = text.substring(note.length)
        }
        return text.trim()
    }

    /**
     * The Reader shows when it is the choice and the session is not a shell. A shell has no transcript, so it
     * always opens in Terminal. Before the list comes, `shell` is null (not known): the app waits for it.
     */
    fun showsReader(readerMode: Boolean, listLoaded: Boolean, shell: Boolean?): Boolean {
        return readerMode && shell != true && (shell != null || listLoaded)
    }

    /**
     * The hub's Text page of a terminal, without the hub's own menus. A hub from before 0.1.50 has no such page: the
     * Reader of the app shows there.
     */
    fun textPage(id: Long): String = "/terminals/$id?view=text&embed=1"

    /** The setting "On a phone, open as" in the reply of /api/prefs: "text" or "term". Null: an older hub, without Text pages. */
    fun phoneView(prefs: String): String? =
        Regex("\"phoneas\"\\s*:\\s*\"(text|term)\"").find(prefs)?.groupValues?.get(1)

    /** Text or Terminal: what the person selected on this device, else the setting of the hub, else Text. */
    fun textMode(chosen: Boolean?, setting: String?): Boolean = chosen ?: (setting != "term")

    // A late preference reply must not replace the Reader while the user types.
    fun applyPhoneView(current: String?, found: String?, retry: Boolean, draft: String?): Boolean =
        draft.isNullOrEmpty() && (current != found || retry)

    // A preference response does not prove that the failed Text page works again.
    fun useTextPage(setting: String?, failed: Boolean, draft: String? = null): Boolean =
        setting != null && !failed && draft.isNullOrEmpty()

    /** Why the Reader has no transcript for a terminal. `listed`: the terminal is on the hub's list. */
    fun noTranscript(listed: Boolean, shell: Boolean): String {
        return when {
            !listed -> "This session is not on the hub's list: it ended or moved. Switch to Terminal to see its screen."
            shell -> "A shell has no transcript. Switch to Terminal to see its screen."
            else -> "No transcript yet. It shows when the agent writes its first message. Switch to Terminal to see the screen."
        }
    }

    /** A hub time (RFC 3339, with or without fractions) in seconds, else 0. */
    fun hubTime(text: String?): Long {
        if (text.isNullOrEmpty()) {
            return 0
        }
        return try {
            OffsetDateTime.parse(text).toEpochSecond()
        } catch (e: DateTimeParseException) {
            0
        }
    }

    /**
     * One row of `GET /api/terminals` (keys as in app-mac Models.swift). `text` gives a field's text, "" when it is
     * missing or null; `number` its number, 0 when missing; `flag` its value, null when missing or null.
     */
    fun session(
        text: (String) -> String, number: (String) -> Long, flag: (String) -> Boolean?, choices: List<Choice> = emptyList(),
    ): Session {
        val recent = maxOf(hubTime(text("last_activity_at")), hubTime(text("last_input_at")), hubTime(text("updated")))
        val since = hubTime(text("needs_owner_since")).takeIf { it > 0 } ?: hubTime(text("state_since"))
        return Session(
            number("id"), text("title"), text("host"), text("cli"), text("provider"), text("cwd"), text("status"),
            text("state"), text("ask"), text("ask_kind"), flag("needs_owner"), number("session_id"),
            text("profile_label").ifEmpty { text("profile") }, text("model_label").ifEmpty { text("model") },
            text("branch"), recent, since, text("ask_input"), choices, text("opened_as").takeIf { it.isNotEmpty() },
        )
    }

    /**
     * The answer buttons of a session: only for a question with a known input, and only choices whose keys are
     * each one digit 1-9 (the hub's contract). Anything else gives no buttons: the text box stays.
     */
    fun answers(s: Session): List<Choice> {
        if (s.askKind != "question" || (s.askInput != "choice" && s.askInput != "yesno")) {
            return emptyList()
        }
        return s.choices.filter { c ->
            c.key.isNotEmpty() && c.label.isNotEmpty() && c.keys.isNotEmpty() && c.keys.all { digit(it) }
        }
    }

    private fun digit(key: String): Boolean {
        return key.length == 1 && key[0] in '1'..'9'
    }

    /**
     * The question on a session, with its start and choices: new choices or a new start for the same text are
     * another question (the hub's list can miss the moment between two). A tapped
     * or hidden one stays hidden until this changes.
     */
    fun askKey(s: Session): String {
        val choices = answers(s).joinToString("\n") { c ->
            listOf(c.key, c.keys.joinToString(","), c.label, c.detail, c.text.toString()).joinToString("\t")
        }
        return s.id.toString() + "\n" + s.waitingSince + "\n" + s.ask + "\n" + choices
    }

    /**
     * Answered or hidden questions (askKey) that the hub still asks. A question that ended goes, so the same
     * question later shows its buttons again. A session not on the list goes too.
     */
    fun stillAsked(done: Set<String>, all: List<Session>): Set<String> {
        val asked = all.map { askKey(it) }.toSet()
        return done.filter { it in asked }.toSet()
    }

    /** Words with one space between them. */
    private fun one(text: String): String {
        return text.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")
    }
}
