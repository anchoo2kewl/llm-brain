package app.llmbrain.hub.mobile;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * The Reader's data. First {@code GET /api/sessions/{id}/messages?after=N} (JSON, hub 0.1.25 and later). A hub
 * without it answers 404, and the Reader then reads the chat view, {@code GET /sessions/{id}/more?view=chat&after=N},
 * as HTML. With after=0 the hub sends the newest 400 messages, then only the ones after the last id. The same rules as
 * the iPhone app's ReaderFeed.swift. It needs only the JDK, so test.sh can run it.
 */
final class ReaderFeed {
    private ReaderFeed() {}

    /** One row: user, assistant, tool, result, thinking or context. */
    static final class Item {
        final long id;
        final String kind;
        /** The prompt, answer, thinking or context; a tool call's input; a result's output. */
        final String text;
        String tool = "";
        String output;
        boolean failed;
        /** The tool call that a result answers. Only the JSON route gives it. */
        String useId = "";
        /** An answer as blocks, made when the page is read. */
        List<Block> blocks = new ArrayList<>();

        Item(long id, String kind, String text) {
            this.id = id;
            this.kind = kind;
            this.text = text;
        }
    }

    /** A Markdown block: text, heading or code. */
    static final class Block {
        final String kind;
        final String text;

        Block(String kind, String text) {
            this.kind = kind;
            this.text = text;
        }

        @Override
        public String toString() {
            return kind + ":" + text;
        }
    }

    private static final Pattern HEAD = Pattern.compile("^(\\w+) k-(\\w+)( meta)?\" id=\"m(\\d+)\"");
    private static final Pattern NAME = Pattern.compile("<span class=\"tname\">(.*?)</span>", Pattern.DOTALL);
    private static final Pattern INPUT = Pattern.compile("<div class=\"lbl\">input</div><pre>(.*?)</pre>", Pattern.DOTALL);
    private static final Pattern FOLDED =
            Pattern.compile("<div class=\"lbl\" id=\"m\\d+\">(\\w+)</div><pre class=\"(\\w*)\">(.*?)</pre>", Pattern.DOTALL);
    private static final Pattern RESULT = Pattern.compile("<pre class=\"(\\w*)\">(.*?)</pre>", Pattern.DOTALL);
    private static final Pattern TEXT = Pattern.compile("<div class=\"txt(?: clamp)?\">(.*?)</div>", Pattern.DOTALL);
    private static final Pattern HEADING = Pattern.compile("^#{1,6}\\s+(.+)$");
    private static final Map<String, String> NAMED = new HashMap<>();

    static {
        NAMED.put("lt", "<");
        NAMED.put("gt", ">");
        NAMED.put("amp", "&");
        NAMED.put("quot", "\"");
        NAMED.put("apos", "'");
        NAMED.put("nbsp", " ");
    }

    static String path(long session, long after) {
        return "/sessions/" + session + "/more?view=chat&after=" + after;
    }

    static String jsonPath(long session, long after) {
        return "/api/sessions/" + session + "/messages?after=" + after;
    }

    /** A hub that does not have the JSON route. */
    static boolean lacksJson(int status) {
        return status == 404 || status == 405;
    }

    /** One message of the JSON route, with the same rules as the hub's chat template. */
    static Item fromMessage(long id, String role, String kind, boolean meta, String text, String toolName, String useId,
            String toolInput, boolean isError) {
        switch (kind) {
            case "tool_use": {
                Item row = new Item(id, "tool", toolInput);
                row.tool = toolName.isEmpty() ? "tool" : toolName;
                row.useId = useId;
                return row;
            }
            case "tool_result": {
                Item row = new Item(id, "result", text);
                row.failed = isError;
                row.useId = useId;
                return row;
            }
            case "thinking":
                return new Item(id, "thinking", text);
            default:
                if (meta) {
                    return new Item(id, "context", text);
                }
                if (role.equals("user")) {
                    return new Item(id, "user", text);
                }
                Item row = new Item(id, "assistant", text);
                row.blocks = blocks(text);
                return row;
        }
    }

    /** The rows of one page. The hub escapes all text, so a message's start cannot occur in its text. */
    static List<Item> parse(String html) {
        List<Item> out = new ArrayList<>();
        String[] parts = html.split("<div class=\"msg ", -1);
        for (int i = 1; i < parts.length; i++) {
            Item row = item(parts[i]);
            if (row != null) {
                out.add(row);
            }
        }
        return out;
    }

    private static Item item(String part) {
        Matcher head = HEAD.matcher(part);
        if (!head.find()) {
            return null;
        }
        String role = head.group(1);
        String kind = head.group(2);
        boolean meta = head.group(3) != null;
        long id;
        try {
            id = Long.parseLong(head.group(4));
        } catch (NumberFormatException e) {
            return null; // an id too large for a long
        }
        switch (kind) {
            case "tool_use": {
                Item row = new Item(id, "tool", group(INPUT, part, 1));
                Matcher name = NAME.matcher(part);
                row.tool = name.find() ? unescape(name.group(1)) : "tool";
                Matcher folded = FOLDED.matcher(part);
                if (folded.find()) {
                    row.output = unescape(folded.group(3));
                    row.failed = folded.group(1).equals("error");
                }
                return row;
            }
            case "tool_result": {
                Matcher result = RESULT.matcher(part);
                if (!result.find()) {
                    return null;
                }
                Item row = new Item(id, "result", unescape(result.group(2)));
                row.failed = result.group(1).equals("err");
                return row;
            }
            default: {
                String text = group(TEXT, part, 1);
                if (kind.equals("thinking")) {
                    return new Item(id, "thinking", text);
                }
                if (meta) {
                    return new Item(id, "context", text);
                }
                if (role.equals("user")) {
                    return new Item(id, "user", text);
                }
                Item row = new Item(id, "assistant", text);
                row.blocks = blocks(text);
                return row;
            }
        }
    }

    private static String group(Pattern pattern, String text, int group) {
        Matcher m = pattern.matcher(text);
        return m.find() ? unescape(m.group(group)) : "";
    }

    /** Go's html/template writes &lt; &gt; &amp; and numeric forms such as &#34; &#39; &#43;. */
    static String unescape(String text) {
        if (text.indexOf('&') < 0) {
            return text;
        }
        StringBuilder out = new StringBuilder(text.length());
        int i = 0;
        while (i < text.length()) {
            char c = text.charAt(i);
            int semi = c == '&' ? text.indexOf(';', i) : -1;
            if (semi > i && semi - i <= 10) {
                String name = text.substring(i + 1, semi);
                String value = null;
                try {
                    if (name.startsWith("#x") || name.startsWith("#X")) {
                        value = new String(Character.toChars(Integer.parseInt(name.substring(2), 16)));
                    } else if (name.startsWith("#")) {
                        value = new String(Character.toChars(Integer.parseInt(name.substring(1))));
                    } else {
                        value = NAMED.get(name);
                    }
                } catch (IllegalArgumentException e) {
                    value = null; // not a number, or not a character
                }
                if (value != null) {
                    out.append(value);
                    i = semi + 1;
                    continue;
                }
            }
            out.append(c);
            i++;
        }
        return out.toString();
    }

    /** Markdown as blocks: fenced code, headings, and text. The view renders the marks inside a text block. */
    static List<Block> blocks(String markdown) {
        List<Block> out = new ArrayList<>();
        List<String> text = new ArrayList<>();
        List<String> code = null;
        for (String line : markdown.split("\n", -1)) {
            String bare = line.trim();
            if (bare.startsWith("```")) {
                if (code != null) {
                    out.add(new Block("code", String.join("\n", code)));
                    code = null;
                } else {
                    flush(out, text);
                    code = new ArrayList<>();
                }
            } else if (code != null) {
                code.add(line);
            } else {
                Matcher heading = HEADING.matcher(bare);
                if (heading.find()) {
                    flush(out, text);
                    out.add(new Block("heading", heading.group(1)));
                } else {
                    text.add(line);
                }
            }
        }
        if (code != null) {
            out.add(new Block("code", String.join("\n", code))); // an answer still being written
        }
        flush(out, text);
        return out;
    }

    private static void flush(List<Block> out, List<String> text) {
        String joined = String.join("\n", text).replaceAll("^\n+|\n+$", "");
        if (!joined.isEmpty()) {
            out.add(new Block("text", joined));
        }
        text.clear();
    }

    /** Bold and code marks inside a text block, as parts: {"b"|"code"|"", text}. */
    static List<String[]> inline(String text) {
        List<String[]> out = new ArrayList<>();
        Matcher m = Pattern.compile("\\*\\*(.+?)\\*\\*|`([^`\n]+)`").matcher(text);
        int at = 0;
        while (m.find()) {
            if (m.start() > at) {
                out.add(new String[] {"", text.substring(at, m.start())});
            }
            out.add(m.group(1) != null ? new String[] {"b", m.group(1)} : new String[] {"code", m.group(2)});
            at = m.end();
        }
        if (at < text.length()) {
            out.add(new String[] {"", text.substring(at)});
        }
        return out;
    }

    private static final String[] ARG_KEYS = {"command", "file_path", "path", "pattern", "url", "query", "description",
        "prompt"};
    /** A tool call on one line, as the CLI shows it: Bash(git status), Read(main.go). */
    static String toolLine(Item row) {
        String arg = row.text;
        if (row.text.trim().startsWith("{")) {
            arg = "";
            for (String key : ARG_KEYS) {
                String value = stringValue(row.text, key);
                if (value != null && !value.isEmpty()) {
                    arg = jsonText(value);
                    break;
                }
            }
        }
        arg = arg.trim().replaceAll("\\s+", " ");
        if (arg.codePointCount(0, arg.length()) > 120) {
            arg = arg.substring(0, arg.offsetByCodePoints(0, 119)) + "…";
        }
        return arg.isEmpty() ? row.tool : row.tool + "(" + arg + ")";
    }

    /**
     * The raw inside of the first string value of {@code "key"}, or null. A loop, not a regex: Java's regex engine
     * recurses for each repeat and overflows the stack on a long value.
     */
    static String stringValue(String json, String key) {
        String name = "\"" + key + "\"";
        for (int at = json.indexOf(name); at >= 0; at = json.indexOf(name, at + 1)) {
            int i = skipSpace(json, at + name.length());
            if (i >= json.length() || json.charAt(i) != ':') {
                continue;
            }
            i = skipSpace(json, i + 1);
            if (i >= json.length() || json.charAt(i) != '"') {
                continue;
            }
            for (int j = i + 1; j < json.length(); j++) {
                char c = json.charAt(j);
                if (c == '\\') {
                    j++;
                } else if (c == '"') {
                    return json.substring(i + 1, j);
                }
            }
            return null;
        }
        return null;
    }

    private static int skipSpace(String text, int i) {
        while (i < text.length() && Character.isWhitespace(text.charAt(i))) {
            i++;
        }
        return i;
    }

    /** The text of a JSON string's inside. */
    private static String jsonText(String s) {
        StringBuilder out = new StringBuilder();
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c != '\\' || i + 1 >= s.length()) {
                out.append(c);
                continue;
            }
            char e = s.charAt(++i);
            switch (e) {
                case 'n':
                    out.append('\n');
                    break;
                case 't':
                    out.append('\t');
                    break;
                case 'r':
                    out.append('\r');
                    break;
                case 'u':
                    if (i + 4 < s.length()) {
                        try {
                            out.append((char) Integer.parseInt(s.substring(i + 1, i + 5), 16));
                            i += 4;
                            break;
                        } catch (NumberFormatException ignored) {
                            // keep the text as it is
                        }
                    }
                    out.append(e);
                    break;
                default:
                    out.append(e);
                    break;
            }
        }
        return out.toString();
    }

    /**
     * New rows go after the old ones. A row that is there already stays as it is. A result with its tool call's id
     * goes into that call's row, also when the call came on an earlier page.
     */
    static List<Item> merged(List<Item> old, List<Item> fresh) {
        List<Item> out = new ArrayList<>(old);
        long last = old.isEmpty() ? 0 : old.get(old.size() - 1).id;
        for (Item row : fresh) {
            if (row.id <= last) {
                continue;
            }
            Item call = row.kind.equals("result") && !row.useId.isEmpty() ? callOf(out, row.useId) : null;
            if (call == null) {
                out.add(row);
            } else if (call.output == null) {
                call.output = row.text;
                call.failed = row.failed;
            } // else: the same result again (a page asked twice); the call has it already

        }
        return out;
    }

    private static Item callOf(List<Item> rows, String useId) {
        for (int i = rows.size() - 1; i >= 0; i--) {
            Item row = rows.get(i);
            if (row.kind.equals("tool") && row.useId.equals(useId)) {
                return row;
            }
        }
        return null;
    }

    /** Milliseconds to the next ask: soon while the agent writes, less often for a conversation that has stopped. */
    static long pollDelay(boolean live) {
        return live ? 2000 : 10000;
    }

    /**
     * The workspace watch opens the Reader when the Reader is the choice, none is open, the workspace shows a
     * terminal, and back did not just close that terminal's Reader.
     */
    static boolean opensOnWorkspace(boolean readerMode, boolean readerOpen, long shown, long dismissed) {
        return readerMode && !readerOpen && shown > 0 && shown != dismissed;
    }

    /** Every 15th ask (30 s while live) looks for a new transcript of the terminal, as after a /clear. */
    static boolean recheckSession(int polls) {
        return polls > 0 && polls % 15 == 0;
    }

    /**
     * The transcript to read after a check of /api/terminals. A terminal that ended has no session_id there: the
     * Reader keeps the one it reads. Only another transcript (a /clear) replaces it.
     */
    static long transcriptAfterCheck(long current, long found) {
        return found > 0 ? found : current;
    }

    /** The terminal on a page: /terminals/N, else 0. */
    static long terminalOf(String path) {
        Matcher m = Pattern.compile("^/terminals/(\\d{1,18})$").matcher(path == null ? "" : path);
        return m.find() ? Long.parseLong(m.group(1)) : 0;
    }
}
