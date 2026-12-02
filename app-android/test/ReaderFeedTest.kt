package app.llmbrain.hub.mobile

/** The Reader's page rules. The iPhone app's tests check the same page. Run app-android/test.sh. */
object ReaderFeedTest {
    private var failures = 0

    private fun expect(ok: Boolean, what: String) {
        if (!ok) {
            failures++
            println("FAIL: $what")
        }
    }

    // A synthetic page in the shape of the hub's chat view (parts.html "item").
    private val PAGE = listOf(
        "<div class=\"msg system k-text meta\" id=\"m10\">",
        "<details class=\"metab\"><summary>system context <span class=\"mut small\">hello</span></summary>" +
            "<div class=\"txt\">[status] ready</div></details>",
        "</div><div class=\"msg user k-text\" id=\"m11\">",
        "<div class=\"who\">user <a class=\"mut small ts\" href=\"#m11\" title=\"t\">x</a></div>",
        "<div class=\"txt\">Fix the &#34;build&#34; &amp; run it &lt;now&gt; &#43;1 &#x1F600;</div>",
        "</div><div class=\"msg assistant k-tool_use\" id=\"m12\">",
        "<details class=\"tool\"><summary><span class=\"tname\">Bash</span> <span class=\"mut small\">x</span></summary>",
        "<div class=\"lbl\">input</div><pre>{",
        "  &#34;command&#34;: &#34;ls -la   src \\&#34;a\\&#34;&#34;",
        "}</pre>",
        "<div class=\"lbl\" id=\"m14\">error</div><pre class=\"err\">no such file",
        "line 2</pre>",
        "</details>",
        "</div><div class=\"msg assistant k-tool_use\" id=\"m15\">",
        "<details class=\"tool\"><summary><span class=\"tname\">Read</span></summary>",
        "<div class=\"lbl\">input</div><pre>{&#34;file_path&#34;:&#34;/a/b.go&#34;}</pre>",
        "</details>",
        "</div><div class=\"msg user k-tool_result\" id=\"m16\">",
        "<details class=\"tool\"><summary><span class=\"tname\">result</span></summary><pre class=\"\">package main</pre></details>",
        "</div><div class=\"msg assistant k-thinking\" id=\"m17\">",
        "<details class=\"think\"><summary>thinking</summary><div class=\"txt\">Let me look.</div></details>",
        "</div><div class=\"msg assistant k-text\" id=\"m18\">",
        "<div class=\"who\">assistant</div>",
        "<div class=\"txt clamp\">## Done",
        "Fixed **two** files: `a.go` and",
        "`b.go`.",
        "",
        "```go",
        "x := 1 &lt; 2",
        "```",
        "Tail</div><button type=\"button\" class=\"more\">show all</button>",
        "</div>",
    ).joinToString("\n")

    @JvmStatic
    fun main(args: Array<String>) {
        val rows = ReaderFeed.parse(PAGE)
        val ids = StringBuilder()
        val kinds = StringBuilder()
        for (row in rows) {
            ids.append(row.id).append(' ')
            kinds.append(row.kind).append(' ')
        }
        expect(ids.toString() == "10 11 12 15 16 17 18 ", "rows: $ids")
        expect(kinds.toString() == "context user tool tool result thinking assistant ", "kinds: $kinds")
        expect(rows[1].text == "Fix the \"build\" & run it <now> +1 😀", "entities: " + rows[1].text)
        val bash = rows[2]
        expect(bash.tool == "Bash" && bash.failed && "no such file\nline 2" == bash.output, "a folded failed result")
        expect(ReaderFeed.toolLine(bash) == "Bash(ls -la src \"a\")", "tool line: " + ReaderFeed.toolLine(bash))
        expect(rows[3].output == null && ReaderFeed.toolLine(rows[3]) == "Read(/a/b.go)", "a waiting tool call")
        expect(rows[4].text == "package main" && !rows[4].failed, "a result from a later page is its own row")
        expect(rows[0].text == "[status] ready" && rows[5].text == "Let me look.", "context and thinking")
        expect(
            rows[6].blocks.toString() ==
                "[heading:Done, text:Fixed **two** files: `a.go` and\n`b.go`., code:x := 1 < 2, text:Tail]",
            "blocks: " + rows[6].blocks,
        )
        expect(ReaderFeed.blocks("```\nstill open").toString() == "[code:still open]", "an open code block")
        expect(ReaderFeed.parse("").isEmpty() && ReaderFeed.parse("<div class=\"msg broken").isEmpty(), "an empty page")
        expect(
            ReaderFeed.unescape("a &bogus; & &#xZZ; &#99999999; b") == "a &bogus; & &#xZZ; &#99999999; b",
            "unknown entities stay",
        )
        val hub = "http://127.0.0.1:18787"
        expect(ReaderFeed.termViewUrl("$hub/terminals/7") == "$hub/terminals/7?view=term", "a bare terminal link")
        expect(ReaderFeed.termViewUrl("$hub/terminals/7?view=chat&x=1#m3") == "$hub/terminals/7?x=1&view=term#m3",
            "the Chat view becomes the CLI view; other values and the fragment stay")
        expect(ReaderFeed.termViewUrl("$hub/terminals/7?view=term") == null, "already the CLI view: no reload")
        expect(ReaderFeed.termViewUrl("$hub/terminals/7?a=1&view=term") == null, "view=term after other values")
        expect(ReaderFeed.termViewUrl("$hub/sessions/7?view=chat") == null, "not a terminal page")
        expect(ReaderFeed.termViewUrl("$hub/terminals/7/ws") == null && ReaderFeed.termViewUrl("about:blank") == null,
            "no terminal page: no change")
        expect(ReaderFeed.unescape("a&nbsp;b") == "a\u00A0b", "&nbsp; is a no-break space, not a plain space")

        val parts = ReaderFeed.inline("a **b** `c` d")
        expect(
            parts.size == 5 && parts[1][0] == "b" && parts[1][1] == "b" &&
                parts[3][0] == "code" && parts[4][1] == " d",
            "inline marks",
        )

        val first = ArrayList(rows.subList(0, 3))
        expect(ReaderFeed.merged(first, rows.subList(2, rows.size)).size == rows.size, "no row twice")
        expect(ReaderFeed.pollDelay(true) < ReaderFeed.pollDelay(false), "a stopped conversation is asked less often")
        expect(ReaderFeed.path(7, 0) == "/sessions/7/more?view=chat&after=0", "the first page")
        expect(
            ReaderFeed.terminalOf("/terminals/42") == 42L && ReaderFeed.terminalOf("/terminals/42/ws") == 0L &&
                ReaderFeed.terminalOf("/workspace") == 0L && ReaderFeed.terminalOf(null) == 0L,
            "the terminal of a page",
        )

        // The JSON route (hub 0.1.25): a result joins its call by id, also on a later page.
        val json = ReaderFeed.merged(
            ArrayList(),
            listOf(
                ReaderFeed.fromMessage(20, "user", "text", false, "go", "", "", "", false),
                ReaderFeed.fromMessage(21, "assistant", "tool_use", false, "", "Bash", "t1", "{\"command\":\"ls\"}", false),
                ReaderFeed.fromMessage(22, "assistant", "tool_use", false, "", "", "t2", "{}", false),
                ReaderFeed.fromMessage(23, "user", "tool_result", false, "a.go", "", "t1", "", true),
                ReaderFeed.fromMessage(24, "system", "text", true, "ctx", "", "", "", false),
            ),
        )
        expect(json.size == 4 && "a.go" == json[1].output && json[1].failed, "a joined result")
        expect(json[2].tool == "tool" && json[3].kind == "context", "json kinds")
        val joined = ReaderFeed.merged(
            json,
            listOf(ReaderFeed.fromMessage(30, "user", "tool_result", false, "pkg", "", "t2", "", false)),
        )
        expect(joined.size == 4 && "pkg" == joined[2].output, "a result on a later page joins its call")
        val twice = ReaderFeed.merged(
            json.subList(0, 2),
            listOf(ReaderFeed.fromMessage(23, "user", "tool_result", false, "a.go", "", "t1", "", true)),
        )
        expect(twice.size == 2, "a folded result that comes again adds no row")
        expect(
            !ReaderFeed.recheckSession(0) && ReaderFeed.recheckSession(15) && !ReaderFeed.recheckSession(16) &&
                ReaderFeed.recheckSession(30),
            "a new transcript (after /clear) is looked for every 15th ask",
        )
        expect(ReaderFeed.transcriptAfterCheck(7, 0) == 7L, "a terminal that ended keeps its transcript")
        expect(
            ReaderFeed.transcriptAfterCheck(7, 9) == 9L && ReaderFeed.transcriptAfterCheck(0, 9) == 9L,
            "a new transcript (after /clear) replaces it",
        )
        expect(
            ReaderFeed.lacksJson(404) && !ReaderFeed.lacksJson(500) && !ReaderFeed.lacksJson(200),
            "only a missing route falls back to HTML",
        )
        expect(ReaderFeed.jsonPath(7, 3) == "/api/sessions/7/messages?after=3", "the JSON route")

        // A long value must not overflow the stack of the regex engine.
        val big = StringBuilder("{\"prompt\":\"")
        for (i in 0 until 200000) {
            big.append(if (i % 50 == 0) "\\n" else "x")
        }
        val agent = ReaderFeed.Item(1, "tool", big.append("\"}").toString())
        agent.tool = "Agent"
        expect(
            ReaderFeed.toolLine(agent).startsWith("Agent(xxxx") && ReaderFeed.toolLine(agent).endsWith("…)"),
            "a long tool input",
        )
        val output = StringBuilder()
        for (i in 0 until 100000) {
            output.append("line &lt;").append(i).append("&gt;\n")
        }
        val huge = ReaderFeed.parse(
            "<div class=\"msg assistant k-tool_use\" id=\"m5\">" +
                "<span class=\"tname\">Bash</span><div class=\"lbl\">input</div><pre>{}</pre>" +
                "<div class=\"lbl\" id=\"m6\">output</div><pre class=\"\">" + output + "</pre></details></div>",
        )
        expect(huge.size == 1 && huge[0].output?.startsWith("line <0>") == true, "a very large tool output")
        expect(ReaderFeed.terminalOf("/terminals/99999999999999999999") == 0L, "an id too large")
        expect(
            ReaderFeed.parse("<div class=\"msg user k-text\" id=\"m99999999999999999999\">").isEmpty(),
            "a row id too large",
        )

        if (failures > 0) {
            System.exit(1)
        }
        println("reader tests: ok")
    }
}
