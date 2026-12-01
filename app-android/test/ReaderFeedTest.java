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

        if (failures > 0) {
            System.exit(1);
        }
        System.out.println("reader tests: ok");
    }
}
