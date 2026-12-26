package app.llmbrain.hub.mobile

/** The session list's order, the layout by width and the Reader rules. Run app-android/test.sh. */
object SessionBoardTest {
    private var failures = 0

    private fun expect(ok: Boolean, what: String) {
        if (!ok) {
            failures++
            println("FAIL: $what")
        }
    }

    private fun session(
        id: Long, state: String, recent: Long, status: String = "live", askKind: String = "", needs: Boolean? = null,
        since: Long = 0, provider: String = "claude", title: String = "Task $id",
    ): Session {
        return Session(
            id, title, "box-a", "", provider, "~/projects/web-app", status, state, "", askKind, needs, 0, "", "",
            "", recent, since,
        )
    }

    private fun ids(rows: List<SessionBoard.Row>): String {
        return rows.joinToString(",") {
            when (it) {
                is SessionBoard.Row.Heading -> it.text
                is SessionBoard.Row.Item -> it.session.id.toString()
            }
        }
    }

    @JvmStatic
    fun main(args: Array<String>) {
        val shellStartedAgent = SessionBoard.session(
            { key -> mapOf("status" to "live", "provider" to "claude", "opened_as" to "claude")[key].orEmpty() },
            { 0L }, { null },
        )
        expect(!SessionBoard.canRestart(shellStartedAgent), "a CLI started inside a shell cannot restart")
        expect(SessionBoard.canRestart(session(90, "idle", 1)), "a live native agent can restart")
        // Layout by the window's width in dp: S25 Ultra 384, Z Fold outer 475, Z Fold inner 933.
        expect(!SessionBoard.wide(384) && !SessionBoard.wide(475), "the phones and the fold's outer screen are narrow")
        expect(SessionBoard.wide(933) && SessionBoard.wide(600) && !SessionBoard.wide(599), "wide from 600 dp")

        val all = listOf(
            session(1, "working", 100),
            session(2, "waiting", 300, askKind = "done"),
            session(3, "waiting", 50, needs = true, since = 20),
            session(4, "working", 200),
            session(5, "blocked", 10, since = 5), // an older hub: blocked needs you
            session(6, "idle", 999, status = "ended"),
            session(7, "idle", 400, status = "starting"),
        )
        expect(
            ids(SessionBoard.rows(all)) == "Needs you (2),5,3,Working (2),4,1,Quiet (2),7,2",
            "needs you first (longest wait first), then working and quiet (most recent first); no ended ones: " +
                ids(SessionBoard.rows(all)),
        )
        expect(SessionBoard.everything(all).map { it.id } == listOf(5L, 3L, 4L, 1L, 7L, 2L), "the switch menu order")
        expect(ids(SessionBoard.rows(emptyList())) == "", "no sessions: no headings")
        expect(
            !SessionBoard.needsYou(session(8, "blocked", 1, needs = false)),
            "the hub's own flag decides over the state",
        )
        expect(SessionBoard.needsYou(session(9, "waiting", 1, askKind = "question")), "an older hub: a question")
        expect(!SessionBoard.needsYou(session(10, "waiting", 1, askKind = "done")), "a finished turn is a report")

        expect(SessionBoard.stateLabel(session(2, "waiting", 1, askKind = "done")) == "Finished its turn", "done label")
        expect(SessionBoard.stateLabel(session(6, "idle", 1, status = "ended")) == "Ended", "ended label")
        expect(SessionBoard.statusLine(session(1, "working", 1, since = 1000), 1000 + 25 * 60) == "Working 25m", "duration")
        expect(SessionBoard.statusLine(session(1, "working", 1), 5000) == "Working", "no time: only the label")
        expect(SessionBoard.tone(session(2, "waiting", 1, askKind = "error")) == SessionBoard.Tone.BAD, "an error is red")

        expect(SessionBoard.mark(session(1, "working", 1, provider = "codex")) == "CX", "Codex mark")
        expect(SessionBoard.mark(session(1, "working", 1, provider = "shell")) == ">_", "shell mark")
        expect(SessionBoard.title(session(1, "working", 1, title = "\n  Fix   the  login\nmore")) == "Fix the login", "title")
        expect(SessionBoard.title(session(1, "working", 1, title = "")) == "Claude Code", "no title: the CLI")
        expect(SessionBoard.plainAsk("Terminal notification (verify the screen before answering): **Go** on?") == "Go on?", "ask")

        // A shell always opens in Terminal.
        expect(!SessionBoard.showsReader(true, true, true), "a shell never opens in the Reader")
        expect(SessionBoard.showsReader(true, true, false), "an agent opens in the Reader when it is the choice")
        expect(!SessionBoard.showsReader(false, true, false), "Terminal is the choice")
        expect(!SessionBoard.showsReader(true, false, null), "the list has not come: wait for the provider")
        expect(SessionBoard.showsReader(true, true, null), "not on the list: the Reader says why")
        expect(SessionBoard.noTranscript(false, false).contains("not on the hub's list"), "reason: not listed")
        expect(SessionBoard.noTranscript(true, true).startsWith("A shell"), "reason: a shell")
        expect(SessionBoard.noTranscript(true, false).startsWith("No transcript yet"), "reason: none yet")

        expect(SessionBoard.hubTime("2026-11-23T15:04:05.000Z") == 1795446245L, "a hub time with fractions")
        expect(SessionBoard.hubTime("2026-11-23T15:04:05Z") == 1795446245L, "a hub time without fractions")
        expect(SessionBoard.isShell("", "shell") && SessionBoard.isShell("Shell", "") && !SessionBoard.isShell("codex", "shell"), "shell names")
        val unknown = session(11, "blocked", 1, since = 0)
        expect(SessionBoard.everything(listOf(unknown, session(12, "blocked", 1, since = 50))).map { it.id } == listOf(12L, 11L), "an unknown wait goes last")
        fun at(cwd: String, branch: String = "") = Session(1, "", "", "", "claude", cwd, "live", "", "", "", null, 0, "", "", branch, 0, 0)
        expect(SessionBoard.folder(at("/")) == "/" && SessionBoard.folder(at("~")) == "~" && SessionBoard.folder(at("")) == "~", "folder: root and home")
        expect(SessionBoard.folder(at("~/projects/api/")) == "api", "folder: a trailing slash")
        expect(SessionBoard.folder(at("~/x", "main")) == "x" && SessionBoard.folder(at("~/x", "fix/a")) == "x · fix/a", "folder: branch")
        expect(SessionBoard.meta(at("~")) == "Claude Code", "meta: only the CLI")
        expect(SessionBoard.duration(30) == "<1m" && SessionBoard.duration(7200) == "2h" && SessionBoard.duration(3 * 86400) == "3d", "durations")
        expect(SessionBoard.hubTime("2026-11-23T10:04:05-05:00") == 1795446245L, "a hub time with an offset")
        expect(
            SessionBoard.tone(session(6, "working", 1, status = "ended", needs = true)) == SessionBoard.Tone.MUTED,
            "an ended session is muted, whatever its last state",
        )
        // A row of the hub's list: the newest activity orders it, also when `updated` is older.
        val row = mapOf(
            "id" to "7", "title" to "Ship it", "provider" to "codex", "status" to "live", "state" to "working",
            "updated" to "2026-11-23T10:00:00Z", "last_activity_at" to "2026-11-23T15:04:05Z",
            "state_since" to "2026-11-23T09:00:00Z", "profile" to "Work", "model" to "gpt-6",
        )
        val parsed = SessionBoard.session(
            { row[it] ?: "" }, { (row[it] ?: "0").toLong() }, { key -> row[key]?.let { it == "true" } },
        )
        expect(parsed.id == 7L && parsed.recent == 1795446245L, "last_activity_at wins over an older updated")
        expect(parsed.waitingSince == SessionBoard.hubTime("2026-11-23T09:00:00Z"), "state_since without needs_owner_since")
        expect(parsed.needsOwner == null && parsed.profile == "Work" && parsed.model == "gpt-6", "fallbacks")
        expect(SessionBoard.hubTime("yesterday") == 0L && SessionBoard.hubTime(null) == 0L, "a bad time is 0")

        // Answer buttons: a question with a known input, and keys of one digit 1-9 only.
        fun asking(input: String, kind: String, vararg choices: Choice) = Session(
            9, "", "", "", "claude", "", "live", "waiting", "Which host?", kind, true, 0, "", "", "", 0, 0, input,
            choices.toList(),
        )
        val one = Choice("1", listOf("1"), "Host A (Recommended)", "Less load.", false)
        val typed = Choice("3", listOf("3"), "Type something.", "", true)
        val bad = Choice("x", listOf("Enter"), "Bad keys", "", false)
        val ten = Choice("10", listOf("1", "0"), "Two digits", "", false)
        val zero = Choice("0", listOf("0"), "Zero", "", false)
        expect(SessionBoard.answers(asking("choice", "question", one, typed)).size == 2, "a choice menu gives its buttons")
        expect(SessionBoard.answers(asking("yesno", "question", one)).size == 1, "a yes/no question gives its buttons")
        expect(SessionBoard.answers(asking("", "question", one)).isEmpty(), "an unknown input gives no buttons")
        expect(SessionBoard.answers(asking("text", "question", one)).isEmpty(), "an input the app does not know: none")
        expect(SessionBoard.answers(asking("choice", "done", one)).isEmpty(), "a report gives no buttons")
        expect(SessionBoard.answers(asking("choice", "question", bad, zero, one)) == listOf(one), "only keys 1-9 go")
        expect(SessionBoard.answers(asking("choice", "question", ten)).isEmpty(), "a key 0 in the keys: no button")
        val noKey = Choice("", listOf("1"), "No key", "", false)
        expect(SessionBoard.answers(asking("choice", "question", noKey)).isEmpty(), "a choice with no key: no button")
        val asked = asking("choice", "question", one)
        val other = asking("choice", "question", Choice("1", listOf("1"), "Host B", "", false))
        expect(SessionBoard.askKey(asked) != SessionBoard.askKey(other), "new choices for the same text: another question")
        val later = Session(9, "", "", "", "claude", "", "live", "waiting", "Which host?", "question", true, 0, "", "", "",
            0, 500, "choice", listOf(one))
        expect(SessionBoard.askKey(asked) != SessionBoard.askKey(later), "the same question again, later: another question")
        val done = setOf(SessionBoard.askKey(asked), SessionBoard.askKey(later))
        expect(SessionBoard.stillAsked(done, listOf(asked)) == setOf(SessionBoard.askKey(asked)), "the hub still asks it: it stays hidden")
        expect(SessionBoard.stillAsked(done, listOf(later)) == setOf(SessionBoard.askKey(later)), "an older answer does not replace a newer one")
        expect(SessionBoard.stillAsked(done, listOf(asking("", ""))).isEmpty(), "the question ended: forgotten")
        expect(SessionBoard.stillAsked(done, emptyList()).isEmpty(), "a session not on the list: forgotten")
        val withChoices = SessionBoard.session(
            { mapOf("ask_input" to "choice", "ask_kind" to "question")[it] ?: "" }, { 0 }, { null }, listOf(one),
        )
        expect(withChoices.askInput == "choice" && withChoices.choices == listOf(one), "the row's input and choices")
        // The hub's needs_owner_since is in the question's identity: the same question asked again after an answer
        // (a new needs_owner_since) shows again. state_since counts only when needs_owner_since is missing.
        fun fromHub(fields: Map<String, String>) = SessionBoard.session(
            { (mapOf("ask_input" to "choice", "ask_kind" to "question", "ask" to "Which host?") + fields)[it] ?: "" },
            { if (it == "id") 9 else 0 }, { null }, listOf(one),
        )
        val first = fromHub(mapOf("needs_owner_since" to "2026-12-02T10:00:00Z", "state_since" to "2026-12-02T09:00:00Z"))
        val again = fromHub(mapOf("needs_owner_since" to "2026-12-02T10:05:00Z", "state_since" to "2026-12-02T09:00:00Z"))
        val moved = fromHub(mapOf("needs_owner_since" to "2026-12-02T10:00:00Z", "state_since" to "2026-12-02T10:01:00Z"))
        val noOwner = fromHub(mapOf("state_since" to "2026-12-02T10:01:00Z"))
        expect(SessionBoard.askKey(first) != SessionBoard.askKey(again), "asked again after an answer: a new question")
        expect(SessionBoard.stillAsked(setOf(SessionBoard.askKey(first)), listOf(again)).isEmpty(), "the answer of the first ask goes")
        expect(SessionBoard.askKey(first) == SessionBoard.askKey(moved), "a new state_since with the same needs_owner_since: the same question")
        expect(SessionBoard.askKey(noOwner) != SessionBoard.askKey(first), "no needs_owner_since: state_since counts")

        // The hub's Text page: only when the hub has the setting; the person's choice wins.
        expect(SessionBoard.phoneView("{\"ask\":\"off\",\"phoneas\":\"term\"}") == "term", "the setting")
        expect(SessionBoard.phoneView("{\"phoneas\":\"text\"}") == "text", "the default setting")
        expect(SessionBoard.phoneView("{\"phoneas\":\"other\"}") == null && SessionBoard.phoneView("") == null, "an older hub")
        expect(!SessionBoard.applyPhoneView("text", "text", true, "hi"), "keep the draft on resume")
        expect(!SessionBoard.applyPhoneView("text", "term", false, " "), "keep the draft when the mode changes")
        expect(SessionBoard.applyPhoneView("text", "text", true, ""), "resume after the draft clears")
        expect(!SessionBoard.applyPhoneView("text", "text", false, null), "skip an unchanged setting")
        expect(SessionBoard.applyPhoneView(null, "text", false, null), "open Text on a supported hub")
        expect(!SessionBoard.useTextPage("text", false, "hi"), "restore the Reader draft after an address change")
        expect(SessionBoard.useTextPage("text", false, ""), "open Text after the saved draft clears")
        expect(!SessionBoard.useTextPage("text", true) && !SessionBoard.useTextPage("term", true), "keep the Reader after a failure")
        expect(SessionBoard.useTextPage("text", false) && !SessionBoard.useTextPage(null, false), "retry only a supported Text page")
        expect(SessionBoard.textMode(null, null) && SessionBoard.textMode(null, "text") && !SessionBoard.textMode(null, "term"), "text by default")
        expect(SessionBoard.textMode(true, "term") && !SessionBoard.textMode(false, "text"), "the choice on this device wins")

        if (failures > 0) {
            System.exit(1)
        }
        println("app-android session board tests: ok")
    }
}
