package app.llmbrain.hub.mobile;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * The Reader's data: the hub's chat view of a conversation, {@code GET /sessions/{id}/more?view=chat&after=N}. With
 * after=0 the hub sends the newest 400 messages, then only the ones after X-Last-Id. The same rules as the iPhone
 * app's ReaderFeed.swift. It needs only the JDK, so test.sh can run it.
 * shortcut: this reads the HTML of the "item" template (hub parts.html); move to a JSON API when the hub has one.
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
        long id = Long.parseLong(head.group(4));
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
                Matcher m = Pattern.compile("\"" + key + "\"\\s*:\\s*\"((?:\\\\.|[^\"\\\\])*)\"").matcher(row.text);
                if (m.find() && !m.group(1).isEmpty()) {
                    arg = jsonText(m.group(1));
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

    /** New rows go after the old ones. A row that is there already stays as it is. */
    static List<Item> merged(List<Item> old, List<Item> fresh) {
        List<Item> out = new ArrayList<>(old);
        long last = old.isEmpty() ? 0 : old.get(old.size() - 1).id;
        for (Item row : fresh) {
            if (row.id > last) {
                out.add(row);
            }
        }
        return out;
    }

    /** Milliseconds to the next ask: soon while the agent writes, less often for a conversation that has stopped. */
    static long pollDelay(boolean live) {
        return live ? 2000 : 10000;
    }

    /** The terminal on a page: /terminals/N, else 0. */
    static long terminalOf(String path) {
        Matcher m = Pattern.compile("^/terminals/(\\d+)$").matcher(path == null ? "" : path);
        return m.find() ? Long.parseLong(m.group(1)) : 0;
    }
}
