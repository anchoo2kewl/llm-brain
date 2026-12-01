package app.llmbrain.hub.mobile;

import java.util.ArrayList;
import java.util.List;

/** The Reader's page rules. The iPhone app's tests check the same page. Run app-android/test.sh. */
public final class ReaderFeedTest {
    private static int failures = 0;

    private static void expect(boolean ok, String what) {
        if (!ok) {
            failures++;
            System.out.println("FAIL: " + what);
        }
    }

    // A synthetic page in the shape of the hub's chat view (parts.html "item").
    private static final String PAGE = String.join("\n",
            "<div class=\"msg system k-text meta\" id=\"m10\">",
            "<details class=\"metab\"><summary>system context <span class=\"mut small\">hello</span></summary>"
                    + "<div class=\"txt\">[status] ready</div></details>",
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
            "</div>");

    public static void main(String[] args) {
        List<ReaderFeed.Item> rows = ReaderFeed.parse(PAGE);
        StringBuilder ids = new StringBuilder();
        StringBuilder kinds = new StringBuilder();
        for (ReaderFeed.Item row : rows) {
            ids.append(row.id).append(' ');
            kinds.append(row.kind).append(' ');
        }
        expect(ids.toString().equals("10 11 12 15 16 17 18 "), "rows: " + ids);
        expect(kinds.toString().equals("context user tool tool result thinking assistant "), "kinds: " + kinds);
        expect(rows.get(1).text.equals("Fix the \"build\" & run it <now> +1 😀"), "entities: " + rows.get(1).text);
        ReaderFeed.Item bash = rows.get(2);
        expect(bash.tool.equals("Bash") && bash.failed && "no such file\nline 2".equals(bash.output), "a folded failed result");
        expect(ReaderFeed.toolLine(bash).equals("Bash(ls -la src \"a\")"), "tool line: " + ReaderFeed.toolLine(bash));
        expect(rows.get(3).output == null && ReaderFeed.toolLine(rows.get(3)).equals("Read(/a/b.go)"), "a waiting tool call");
        expect(rows.get(4).text.equals("package main") && !rows.get(4).failed, "a result from a later page is its own row");
        expect(rows.get(0).text.equals("[status] ready") && rows.get(5).text.equals("Let me look."), "context and thinking");
        expect(rows.get(6).blocks.toString().equals(
                "[heading:Done, text:Fixed **two** files: `a.go` and\n`b.go`., code:x := 1 < 2, text:Tail]"),
                "blocks: " + rows.get(6).blocks);
        expect(ReaderFeed.blocks("```\nstill open").toString().equals("[code:still open]"), "an open code block");
        expect(ReaderFeed.parse("").isEmpty() && ReaderFeed.parse("<div class=\"msg broken").isEmpty(), "an empty page");
        expect(ReaderFeed.unescape("a &bogus; & &#xZZ; &#99999999; b").equals("a &bogus; & &#xZZ; &#99999999; b"),
                "unknown entities stay");

        List<String[]> parts = ReaderFeed.inline("a **b** `c` d");
        expect(parts.size() == 5 && parts.get(1)[0].equals("b") && parts.get(1)[1].equals("b")
                && parts.get(3)[0].equals("code") && parts.get(4)[1].equals(" d"), "inline marks");

        List<ReaderFeed.Item> first = new ArrayList<>(rows.subList(0, 3));
        expect(ReaderFeed.merged(first, rows.subList(2, rows.size())).size() == rows.size(), "no row twice");
        expect(ReaderFeed.pollDelay(true) < ReaderFeed.pollDelay(false), "a stopped conversation is asked less often");
        expect(ReaderFeed.path(7, 0).equals("/sessions/7/more?view=chat&after=0"), "the first page");
        expect(ReaderFeed.terminalOf("/terminals/42") == 42 && ReaderFeed.terminalOf("/terminals/42/ws") == 0
                && ReaderFeed.terminalOf("/workspace") == 0 && ReaderFeed.terminalOf(null) == 0, "the terminal of a page");

        // The JSON route (hub 0.1.25): a result joins its call by id, also on a later page.
        List<ReaderFeed.Item> json = ReaderFeed.merged(new ArrayList<>(), List.of(
                ReaderFeed.fromMessage(20, "user", "text", false, "go", "", "", "", false),
                ReaderFeed.fromMessage(21, "assistant", "tool_use", false, "", "Bash", "t1", "{\"command\":\"ls\"}", false),
                ReaderFeed.fromMessage(22, "assistant", "tool_use", false, "", "", "t2", "{}", false),
                ReaderFeed.fromMessage(23, "user", "tool_result", false, "a.go", "", "t1", "", true),
                ReaderFeed.fromMessage(24, "system", "text", true, "ctx", "", "", "", false)));
        expect(json.size() == 4 && "a.go".equals(json.get(1).output) && json.get(1).failed, "a joined result");
        expect(json.get(2).tool.equals("tool") && json.get(3).kind.equals("context"), "json kinds");
        List<ReaderFeed.Item> joined = ReaderFeed.merged(json,
                List.of(ReaderFeed.fromMessage(30, "user", "tool_result", false, "pkg", "", "t2", "", false)));
        expect(joined.size() == 4 && "pkg".equals(joined.get(2).output), "a result on a later page joins its call");
        List<ReaderFeed.Item> twice = ReaderFeed.merged(json.subList(0, 2),
                List.of(ReaderFeed.fromMessage(23, "user", "tool_result", false, "a.go", "", "t1", "", true)));
        expect(twice.size() == 2, "a folded result that comes again adds no row");
        expect(ReaderFeed.opensOnWorkspace(true, false, 42, 0), "the Reader opens for the picked session");
        expect(!ReaderFeed.opensOnWorkspace(false, false, 42, 0), "not when Terminal is the choice");
        expect(!ReaderFeed.opensOnWorkspace(true, true, 42, 0), "not when a Reader is open");
        expect(!ReaderFeed.opensOnWorkspace(true, false, 0, 0), "not before the workspace shows a session");
        expect(!ReaderFeed.opensOnWorkspace(true, false, 42, 42), "not again for the session that back closed");
        expect(ReaderFeed.opensOnWorkspace(true, false, 43, 42), "for another session after back");
        expect(!ReaderFeed.recheckSession(0) && ReaderFeed.recheckSession(15) && !ReaderFeed.recheckSession(16)
                && ReaderFeed.recheckSession(30), "a new transcript (after /clear) is looked for every 15th ask");
        expect(ReaderFeed.transcriptAfterCheck(7, 0) == 7, "a terminal that ended keeps its transcript");
        expect(ReaderFeed.transcriptAfterCheck(7, 9) == 9 && ReaderFeed.transcriptAfterCheck(0, 9) == 9,
                "a new transcript (after /clear) replaces it");
        expect(ReaderFeed.lacksJson(404) && !ReaderFeed.lacksJson(500) && !ReaderFeed.lacksJson(200),
                "only a missing route falls back to HTML");
        expect(ReaderFeed.jsonPath(7, 3).equals("/api/sessions/7/messages?after=3"), "the JSON route");

        // A long value must not overflow the stack of the regex engine.
        StringBuilder big = new StringBuilder("{\"prompt\":\"");
        for (int i = 0; i < 200000; i++) {
            big.append(i % 50 == 0 ? "\\n" : "x");
        }
        ReaderFeed.Item agent = new ReaderFeed.Item(1, "tool", big.append("\"}").toString());
        agent.tool = "Agent";
        expect(ReaderFeed.toolLine(agent).startsWith("Agent(xxxx") && ReaderFeed.toolLine(agent).endsWith("\u2026)"),
                "a long tool input");
        StringBuilder output = new StringBuilder();
        for (int i = 0; i < 100000; i++) {
            output.append("line &lt;").append(i).append("&gt;\n");
        }
        List<ReaderFeed.Item> huge = ReaderFeed.parse("<div class=\"msg assistant k-tool_use\" id=\"m5\">"
                + "<span class=\"tname\">Bash</span><div class=\"lbl\">input</div><pre>{}</pre>"
                + "<div class=\"lbl\" id=\"m6\">output</div><pre class=\"\">" + output + "</pre></details></div>");
        expect(huge.size() == 1 && huge.get(0).output.startsWith("line <0>"), "a very large tool output");
        expect(ReaderFeed.terminalOf("/terminals/99999999999999999999") == 0, "an id too large");
        expect(ReaderFeed.parse("<div class=\"msg user k-text\" id=\"m99999999999999999999\">").isEmpty(),
                "a row id too large");

        if (failures > 0) {
            System.exit(1);
        }
        System.out.println("reader tests: ok");
    }
}
