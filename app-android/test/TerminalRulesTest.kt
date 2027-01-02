package app.llmbrain.hub.mobile

/** The native terminal's rules: reconnect, URLs, grid, keys, send text, scroll and colours. Run app-android/test.sh. */
object TerminalRulesTest {
    private var failures = 0

    private fun expect(ok: Boolean, what: String) {
        if (!ok) {
            failures++
            println("FAIL: $what")
        }
    }

    private fun next(code: Int, reason: String, status: TerminalRules.Status?, tries: Int): String {
        val n = TerminalRules.afterClose(code, reason, status, tries)
        return "${n.message}|${n.waitMillis}|${n.ended}"
    }

    @JvmStatic
    fun main(args: Array<String>) {
        expect(TerminalRules.wrappedRows(-1, 2, -3, 4) { it == -2 || it == 2 } == -2..3, "links across viewport edges")
        expect(TerminalRules.wrappedRows(0, 0, -1, 1) { true } == -1..1, "stop at screen bounds")
        // The same cases as attach/wire_test.go TestAfterClose.
        val live = { hostLive: Boolean? -> TerminalRules.Status("live", "", hostLive) }
        expect(next(1006, "", null, 0) == "The hub is unreachable. Retrying…|1000|false", "no status, first try")
        expect(next(1006, "", null, 30) == "The hub is unreachable. Retrying…|10000|false", "the wait stops at 10 s")
        expect(next(4000, "x", TerminalRules.Status("starting", "", null), 0) == "Starting…|1500|false", "starting")
        expect(
            next(4000, "the terminal is ended", TerminalRules.Status("ended", "", null), 0) == "the terminal is ended|0|true",
            "a 4000 reason for an ended terminal",
        )
        expect(
            next(1000, "", TerminalRules.Status("failed", "boom", null), 0) == "The terminal has failed. boom|0|true",
            "a failed terminal with its error",
        )
        expect(next(4000, "the agent on m is offline", live(false), 2) == "The machine is offline. Retrying…|2000|false", "offline")
        expect(next(4000, "detached", live(true), 0) == "Reconnecting…|200|false", "detached: quick first retry")
        expect(next(1000, "", live(null), 3) == "Reconnecting…|3000|false", "a plain close, later tries")
        expect(next(4000, "attach failed", live(true), 1) == "attach failed. Retrying…|1000|false", "another 4000 reason")
        expect(next(1006, "attach failed", live(true), 1) == "Reconnecting…|1000|false", "a reason without code 4000 is not shown")

        // The same URLs and frame as attach/wire_test.go TestURLsAndFrames.
        expect(
            TerminalRules.socketUrl("https://hub.tail1.ts.net", 42, 120, 40) == "wss://hub.tail1.ts.net/terminals/42/ws?cols=120&rows=40",
            "wss for https",
        )
        expect(
            TerminalRules.socketUrl("http://127.0.0.1:8787", 7, 80, 24) == "ws://127.0.0.1:8787/terminals/7/ws?cols=80&rows=24",
            "ws for http",
        )
        expect(TerminalRules.statusPath(7) == "/terminals/7/status", "status path")
        expect(TerminalRules.resizeFrame(100, 30) == "{\"t\":\"resize\",\"cols\":100,\"rows\":30}", "resize frame")

        // Grid: 384 dp at 2 px per dp, a 14.4 px cell and 34 px lines with a 26 px first row.
        val g = TerminalRules.grid(768, 1000, 14.4f, 34, 8)
        expect(g.cols == 53 && g.rows == 29, "grid $g")
        expect(TerminalRules.grid(0, 0, 14.4f, 34, 8) == TerminalRules.Grid(4, 4), "no size yet: the smallest grid")
        expect(TerminalRules.grid(500, 500, 0f, 0, 0) == TerminalRules.Grid(4, 4), "no font yet: the smallest grid")
        expect(!TerminalRules.needsResize(g, TerminalRules.Grid(53, 29), 768, 1000), "same grid: no resize")
        expect(TerminalRules.needsResize(g, TerminalRules.Grid(80, 29), 768, 1000), "more columns: resize")
        expect(TerminalRules.needsResize(null, g, 768, 1000), "the first size: resize")
        expect(!TerminalRules.needsResize(null, g, 0, 1000), "a view without a width: no resize")

        expect(TerminalRules.textSize(4f) == 8f && TerminalRules.textSize(40f) == 28f, "text size limits")
        expect(TerminalRules.textSize(13.5f) == 13.5f && TerminalRules.textSize(Float.NaN) == 12f, "text size inside")

        // Keys: what a terminal sends.
        expect(TerminalRules.keyBytes("enter", false) == "\r", "Enter is \\r")
        expect(TerminalRules.keyBytes("backspace", false) == "\u007f", "Backspace is DEL")
        expect(TerminalRules.keyBytes("esc", false) == "\u001b" && TerminalRules.keyBytes("tab", false) == "\t", "Esc, Tab")
        expect(TerminalRules.keyBytes("stab", false) == "\u001b[Z", "Shift Tab")
        expect(TerminalRules.keyBytes("up", false) == "\u001b[A" && TerminalRules.keyBytes("left", false) == "\u001b[D", "arrows")
        expect(TerminalRules.keyBytes("up", true) == "\u001bOA" && TerminalRules.keyBytes("right", true) == "\u001bOC",
            "application cursor keys")
        expect(TerminalRules.keyBytes("ctrlc", false) == "\u0003" && TerminalRules.keyBytes("ctrld", false) == "\u0004", "^C ^D")
        expect(TerminalRules.keyBytes("ctrl", false) == null && TerminalRules.keyBytes("nope", false) == null, "no bytes")
        for (key in TerminalRules.KEYS) {
            expect(key.name == "ctrl" || TerminalRules.keyBytes(key.name, false) != null, "the key ${key.name} has bytes")
        }
        expect(TerminalRules.keysThatFit(listOf(50, 50, 50), 166, 8, 48) == 3, "all keys fit: no More")
        expect(TerminalRules.keysThatFit(listOf(50, 50, 50), 164, 8, 48) == 2, "two keys and More: 50+8+50+8+48")
        expect(TerminalRules.keysThatFit(listOf(50, 50, 50), 163, 8, 48) == 1, "one pixel less: one key and More")
        expect(TerminalRules.keysThatFit(listOf(50, 50, 50, 50), 221, 8, 48) == 2, "two of four keys and More")
        expect(TerminalRules.keysThatFit(listOf(50), 40, 8, 48) == 0, "only More")
        expect(TerminalRules.keysThatFit(emptyList(), 100, 8, 48) == 0, "no keys")
        expect(TerminalRules.control('c'.code) == 3 && TerminalRules.control('C'.code) == 3, "Ctrl+C")
        expect(TerminalRules.control('['.code) == 27 && TerminalRules.control(' '.code) == 0, "Ctrl+[ and Ctrl+Space")
        expect(TerminalRules.control('?'.code) == 0x7f && TerminalRules.control('1'.code) == null, "Ctrl+? and a digit")
        expect(TerminalRules.keyText('a'.code, 0, 0, false, true) == "\u001ba", "Alt+a")
        expect(TerminalRules.keyText('c'.code, 0, 0, true, false) == "\u0003", "Ctrl+c")
        expect(TerminalRules.keyText(0, 0, 0, false, false) == null, "no character")
        expect(TerminalRules.keyText('e'.code, 0xb4, 0xe9, false, false) == "\u00e9", "dead acute + e")
        expect(TerminalRules.keyText('q'.code, 0xb4, 0, false, false) == "\u00b4q", "dead acute + q")
        expect(TerminalRules.keyText('b'.code, 0xb4, 0, false, true) == "\u001bb", "Alt+b after a dead key: no accent")
        expect(TerminalRules.keyText('^'.code, 0xb4, 0, true, false) == "\u001e", "Ctrl+^ after a dead key: no accent")
        expect(TerminalRules.plainAccent(0x02C6) == '^'.code && TerminalRules.plainAccent(0x02DC) == '~'.code &&
            TerminalRules.plainAccent(0xb4) == 0xb4, "a dead ^ and ~ are ASCII")
        expect(TerminalRules.keyText(TerminalRules.plainAccent(0x02C6), 0, 0, true, false) == "\u001e", "Ctrl+dead ^ is ^^")
        expect(TerminalRules.deadKey(0x02C6, 0x02C6, 0x02C6) == Pair("^", 0), "a dead ^ twice types ASCII ^")
        expect(TerminalRules.keyText('q'.code, 0x02DC, 0, false, false) == "~q", "dead ~ + q types ASCII ~")
        for (a in listOf(0x02C6, 0x02DC, 0x02CB)) {
            expect(TerminalRules.keyText(' '.code, a, a, false, false) == String(Character.toChars(TerminalRules.plainAccent(a))),
                "dead ${Integer.toHexString(a)} + Space types ASCII")
        }
        expect(TerminalRules.usesKeyTable(0) && TerminalRules.usesKeyTable('\n'.code) && TerminalRules.usesKeyTable(0x7f),
            "no character, Enter and Delete use the key table")
        expect(!TerminalRules.usesKeyTable(' '.code) && !TerminalRules.usesKeyTable('+'.code) && !TerminalRules.usesKeyTable('1'.code),
            "Space, + and a digit are characters")
        expect(TerminalRules.keyText(' '.code, 0, 0, true, true) == "\u001b\u0000", "Ctrl+Alt+Space is ESC NUL")
        expect(TerminalRules.keyText('+'.code, 0, 0, false, true) == "\u001b+", "Alt+keypad + is ESC +")
        expect(TerminalRules.deadKey(0, 0xb4, 0) == Pair("", 0xb4), "a dead key waits")
        expect(TerminalRules.deadKey(0xb4, 0xb4, 0xb4) == Pair("\u00b4", 0), "the same dead key twice types it once")
        expect(TerminalRules.deadKey(0xb4, 0x60, 0) == Pair("\u00b4", 0x60), "another dead key: the first goes, the second waits")
        expect(TerminalRules.typed("ls\n") == "ls\r" && TerminalRules.typed("a\r\nb") == "a\rb", "typed new lines")

        // The input bar's text.
        expect(!TerminalRules.showsDraft(false, false), "terminal starts with only the prompt")
        expect(TerminalRules.showsDraft(false, true), "draft replaces terminal")
        expect(!TerminalRules.showsDraft(true, true), "shell keeps terminal")
        expect(TerminalRules.sendText("yes") == "yes", "a short text as it is")
        expect(TerminalRules.sendText("a\u0003b\u001b[201~") == "ab[201~", "control characters go")
        expect(TerminalRules.sendText("one\r\ntwo") == "\u001b[200~one\rtwo\u001b[201~", "lines go as one paste")
        expect(TerminalRules.sendText("x".repeat(201)).startsWith("\u001b[200~"), "a long text goes as one paste")
        expect(TerminalRules.plainPunctuation("“hi” — it’s") == "\"hi\" -- it's", "plain punctuation")

        // Scroll.
        expect(TerminalRules.scroll(true, true) == TerminalRules.Scroll.WHEEL, "tmux with the mouse: wheel")
        expect(TerminalRules.scroll(false, true) == TerminalRules.Scroll.ARROWS, "a full-screen program: arrows")
        expect(TerminalRules.scroll(false, false) == TerminalRules.Scroll.HISTORY, "a shell: its history")
        expect(TerminalRules.stepPixels(TerminalRules.Scroll.WHEEL, 30) == 150, "5 lines for each wheel report")
        expect(TerminalRules.stepPixels(TerminalRules.Scroll.HISTORY, 30) == 30, "1 line for each history step")
        expect(TerminalRules.steps(95f, 30) == Pair(3, 5f), "whole steps and the rest")
        expect(TerminalRules.steps(-65f, 30) == Pair(-2, -5f), "steps the other way")
        expect(TerminalRules.steps(10f, 0) == Pair(0, 10f), "no step size")
        expect(TerminalRules.topRow(0, -5, 100) == -5 && TerminalRules.topRow(-98, -5, 100) == -100, "history top")
        expect(TerminalRules.topRow(-2, 5, 100) == 0, "not below the screen")
        expect(
            TerminalRules.topRowAfterOutput(0, 3, 100) == 0 && TerminalRules.topRowAfterOutput(-10, 3, 100) == -13,
            "new output: the live screen stays live, an older view stays on its lines",
        )
        expect(
            TerminalRules.topRowAfterOutput(-50, 0, 0) == 0 && TerminalRules.topRowAfterOutput(-50, 0, 20) == -20,
            "history cleared (ESC[3J): the view stays inside the history",
        )

        // Mouse reports only for a program that turned mouse tracking on: else they show as text ("[<35;101;51M").
        for (alt in listOf(false, true)) {
            expect(TerminalRules.scroll(false, alt) != TerminalRules.Scroll.WHEEL, "no mouse tracking (alt $alt): no wheel")
        }

        // The scroll meter: the iPhone app's line.
        val meter = ScrollMeter()
        expect(meter.summary(60.0) == "frame p50 - p95 - p99 -, 0 late of 0 · latency p50 - p95 -", "an empty meter")
        for (i in 1..100) {
            meter.frame(if (i <= 90) 1 / 60.0 else 0.05)
        }
        meter.latency(0.040)
        expect(meter.late(60.0) == 10, "frames over 1.5 frames are late")
        expect(
            meter.summary(60.0) == "frame p50 16.7 ms p95 50.0 ms p99 50.0 ms, 10 late of 100 · latency p50 40.0 ms p95 40.0 ms",
            "the summary line: ${meter.summary(60.0)}",
        )
        repeat(ScrollMeter.LIMIT + 5) { meter.frame(0.01) }
        expect(meter.frames.size == ScrollMeter.LIMIT, "the meter keeps the last samples only")
        expect(ScrollMeter.percentile(emptyList(), 0.5) == null, "no samples, no percentile")

        // Colours.
        // The row cache keys a row by its selected columns: a selection change must change them.
        val sel = intArrayOf(3, -2, 7, 1) // column 3 of row -2 until column 7 of row 1
        expect(TerminalRules.selectionStart(-3, sel) == -1 && TerminalRules.selectionEnd(2, sel, 80) == -1, "outside")
        expect(TerminalRules.selectionStart(-2, sel) == 3 && TerminalRules.selectionEnd(-2, sel, 80) == 80, "first row")
        expect(TerminalRules.selectionStart(0, sel) == 0 && TerminalRules.selectionEnd(0, sel, 80) == 80, "a middle row")
        expect(TerminalRules.selectionStart(1, sel) == 0 && TerminalRules.selectionEnd(1, sel, 80) == 7, "last row")
        val one = intArrayOf(2, 5, 4, 5)
        expect(TerminalRules.selectionStart(5, one) == 2 && TerminalRules.selectionEnd(5, one, 80) == 4, "one row")
        expect(TerminalRules.selectionStart(5, null) == -1 && TerminalRules.selectionEnd(5, null, 80) == -1, "none")

        val bg = 0x0D1117
        val dark = TerminalRules.minimumContrast(0xCD0000, bg, 4.5)
        expect(TerminalRules.contrast(dark, bg) >= 4.5, "a dark red is raised")
        expect(TerminalRules.minimumContrast(0xE6EDF3, bg, 4.5) == 0xE6EDF3, "a light colour stays")
        expect(TerminalRules.contrast(0xFFFFFF, 0x000000) > 20.9, "white on black is 21")

        val signIn = "https://signin.example.test/oauth?request_uri=urn%3Aietf%3Aparams%3Aoauth%3Arequest_uri%3Ademo&state=a%2Bb%3D"
        val line = "Sign in: ($signIn)"
        expect(TerminalRules.webLink(line, 15) == signIn, "sign-in URL keeps complete encoded query")
        expect(TerminalRules.webLink(line, 0) == null, "text outside URL is not a link")
        expect(TerminalRules.webLink("file:///tmp/demo", 5) == null, "non-web schemes stay blocked")
        expect(TerminalRules.webLink("https://", 2) == null, "missing host stays blocked")
        expect(TerminalRules.webLink("($signIn)", signIn.length + 1) == null, "closing punctuation is not a link")

        expect(TerminalRules.webLink("[(https://example.test)]", 5) == "https://example.test", "nested brackets are not part of URL")
        expect(TerminalRules.webLink("(https://example.test.)", 5) == "https://example.test", "punctuation inside bracket is removed")
        expect(TerminalRules.webLink("README.md main.rs test.sh", 5) == null, "file names are not web links")

        expect(TerminalRules.webLink("HTTPS://example.test/?state=A%2Fb", 1) == "https://example.test/?state=A%2Fb", "normalize only the scheme for Android browser intents")

        val device = "https://example.awsapps.com/start/#/device?user_code=TEST-CODE"
        expect(TerminalRules.recentLinks("$device\n$device https://a@bad.test file:///x") == listOf(device), "device fragment and credentials")
        expect(TerminalRules.recentLinks((1..30).joinToString(" ") { "https://example.test/$it" }).size == 20, "bound session links")
        expect(TerminalRules.webLinks("https://example.test/a_(b)))]").single().second == "https://example.test/a_(b)", "brackets that belong to the link stay")
        val started = System.nanoTime()
        expect(TerminalRules.webLinks("https://example.test/" + ")]".repeat(100_000)).single().second == "https://example.test/", "many brackets")
        expect(System.nanoTime() - started < 2_000_000_000, "many brackets take no time")
        val readerLink = TerminalRules.webLinks("See (https://example.test). ").single()
        expect(readerLink.first == 5..24, "reader link range excludes wrapper punctuation")

        expect(TerminalRules.webLink("`https://example.test/auth`", 5) == "https://example.test/auth", "inline code wrapper is not part of URL")

        val marks = "⏺ Done ⎿ ⏵⏵ on ⏸ ⏹ é ✻ 漢".toByteArray()
        val plain = "● Done ⎿ ▸▸ on ‖ ■ é ✻ 漢"
        expect(String(PlainSymbols().next(marks)) == plain, "marks without a glyph get plain ones")
        for (cut in 0..marks.size) {
            val symbols = PlainSymbols()
            val parts = symbols.next(marks.copyOf(cut)) + symbols.next(marks.copyOfRange(cut, marks.size))
            expect(String(parts) == plain, "marks in two parts, cut at $cut")
        }
        expect(PlainSymbols().next(ByteArray(0)).isEmpty(), "no bytes")

        if (failures > 0) {
            System.exit(1)
        }
        println("app-android terminal rules tests: ok")
    }
}
