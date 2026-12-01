package app.llmbrain.hub.mobile;

import android.app.Activity;
import android.graphics.Color;
import android.graphics.Typeface;
import android.text.SpannableStringBuilder;
import android.text.Spanned;
import android.text.style.BackgroundColorSpan;
import android.text.style.ForegroundColorSpan;
import android.text.style.RelativeSizeSpan;
import android.text.style.StyleSpan;
import android.text.style.TypefaceSpan;
import android.view.View;
import android.view.ViewGroup;
import android.widget.AbsListView;
import android.widget.BaseAdapter;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.Proxy;
import java.net.SocketTimeoutException;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * A native view of one terminal's conversation: prompts, answers with their Markdown, and tool calls on one line
 * each. Its input box sends to the same terminal. It asks the hub only for the messages after the last one it has.
 */
final class ReaderScreen extends LinearLayout {
    private static final int TIMEOUT_MILLIS = 15000;
    private static final int SEND_TIMEOUT_MILLIS = 30000;
    private static final int MAX_REPLY = 32 * 1024 * 1024;
    private static final int CODE_LIMIT = 6000;

    private final Activity activity;
    private final String origin;
    private final long terminal;
    private final ListView list;
    private final TextView status;
    private final Rows rows = new Rows();
    private final Set<Long> open = new HashSet<>();
    private final EditText field;
    private final Button send;
    private final String draftKey;
    /** A send that failed. Apart from `status`, so a good poll does not hide it. */
    private final TextView sendProblem;
    /** The poll thread; another value tells an old thread to end. */
    private volatile Thread worker;
    /** Kept across a pause, so the Reader goes on from its last message. `after` moves on the main thread. */
    private volatile long session;
    private volatile long after;
    private volatile boolean html; // the hub has no JSON route
    /** Goes up when the terminal's transcript changes (a /clear): older answers are dropped. */
    private volatile int transcript;
    private int polls;

    /** What the activity does when a send ends: (draft key, text, null or why it failed). */
    interface Sent {
        void sent(String key, String text, String problem);
    }

    /**
     * {@code drafts}: the unsent text of each terminal, kept by the activity under {@code draftKey}. {@code pending}:
     * the keys with a send under way, also kept by the activity, so a Reader opened again cannot send twice.
     */
    ReaderScreen(Activity activity, String origin, long terminal, Map<String, String> drafts, Set<String> pending,
            String draftKey, Sent sent) {
        super(activity);
        this.draftKey = draftKey;
        this.activity = activity;
        this.origin = origin;
        this.terminal = terminal;
        setOrientation(VERTICAL);
        setBackgroundColor(color(R.color.background));

        status = new TextView(activity);
        status.setTextColor(Color.rgb(0xFB, 0xBF, 0x24));
        status.setPadding(dp(12), dp(4), dp(12), dp(4));
        status.setText("Loading…");
        addView(status);

        list = new ListView(activity);
        list.setDivider(null);
        list.setAdapter(rows);
        // Opens at the bottom, and follows new rows only while the newest row is on the screen.
        list.setStackFromBottom(true);
        list.setTranscriptMode(AbsListView.TRANSCRIPT_MODE_NORMAL);
        list.setOnItemClickListener((parent, view, position, id) -> {
            ReaderFeed.Item row = rows.items.get(position);
            if (!row.kind.equals("user") && !row.kind.equals("assistant")) {
                if (!open.remove(row.id)) {
                    open.add(row.id);
                }
                rows.notifyDataSetChanged();
            }
        });
        addView(list, new LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));

        sendProblem = new TextView(activity);
        sendProblem.setTextColor(Color.rgb(0xFB, 0xBF, 0x24));
        sendProblem.setPadding(dp(12), dp(4), dp(12), 0);
        sendProblem.setVisibility(GONE);
        LinearLayout input = new LinearLayout(activity);
        input.setPadding(dp(8), dp(6), dp(8), dp(6));
        field = new EditText(activity);
        field.setText(drafts.getOrDefault(draftKey, ""));
        field.setHint("Message the agent");
        field.setTextColor(color(R.color.text));
        field.setHintTextColor(color(R.color.muted));
        field.setMaxLines(5);
        send = new Button(activity);
        send.setText("Send");
        send.setAllCaps(false);
        send.setEnabled(!pending.contains(draftKey));
        send.setOnClickListener(v -> {
            String text = field.getText().toString();
            if (text.trim().isEmpty() || pending.contains(draftKey)) {
                return;
            }
            pending.add(draftKey);
            send.setEnabled(false);
            new Thread(() -> {
                String problem = sendText(text);
                // The activity ends the send for the Reader on the screen, which can be a new one.
                activity.runOnUiThread(() -> sent.sent(draftKey, text, problem));
            }).start();
        });
        input.addView(field, new LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        input.addView(send);
        addView(sendProblem);
        addView(input);
    }

    String draftKey() {
        return draftKey;
    }

    /** A send ended. On success the input box empties when it still holds the text: the person can type on. */
    void finished(String text, String problem) {
        send.setEnabled(true);
        if (problem == null) {
            if (field.getText().toString().equals(text)) {
                field.setText("");
            }
            sendProblem.setVisibility(GONE);
        } else {
            sendProblem.setText(problem);
            sendProblem.setVisibility(VISIBLE);
        }
    }

    /** The text in the input box, kept while the Terminal shows. */
    String draft() {
        return field.getText().toString();
    }

    void start() {
        if (worker != null) {
            return;
        }
        Thread next = new Thread(this::run);
        worker = next;
        next.start();
    }

    /** The old thread can still wait on a request; it ends after it, and drops what it got. */
    void stop() {
        Thread old = worker;
        worker = null;
        if (old != null) {
            old.interrupt();
        }
    }

    private boolean current() {
        return Thread.currentThread() == worker;
    }

    /** The poll loop, away from the main thread. */
    private void run() {
        while (current()) {
            boolean live = true;
            try {
                // A /clear starts a new transcript for the same terminal: look again now and then.
                if (session == 0 || ReaderFeed.recheckSession(polls++)) {
                    long found = sessionOf();
                    if (!current()) {
                        return;
                    }
                    long next = ReaderFeed.transcriptAfterCheck(session, found);
                    if (session != 0 && next != session) {
                        transcript++;
                        after = 0;
                        html = false;
                        int now = transcript;
                        activity.runOnUiThread(() -> {
                            if (now == transcript) {
                                rows.items = new ArrayList<>();
                                open.clear();
                                rows.notifyDataSetChanged();
                            }
                        });
                    }
                    session = next;
                    if (session == 0) {
                        show("No transcript for this session yet. A shell has none. Switch to Terminal to see its screen.");
                        live = false;
                    }
                }
                if (session != 0) {
                    int asked = transcript;
                    Page page = fetch(session, after);
                    if (!current()) {
                        return;
                    }
                    live = page.live;
                    Thread self = Thread.currentThread();
                    activity.runOnUiThread(() -> {
                        if (self != worker || asked != transcript) {
                            return; // a pause stopped this thread, or the transcript changed; ask again
                        }
                        // The cursor moves only with the rows. The cursor is the hub's: a result folded into a tool row
                        // has a higher id than the row. A page that comes twice adds no row twice (merged).
                        if (page.last > after) {
                            after = page.last;
                        }
                        status.setVisibility(GONE);
                        if (!page.rows.isEmpty()) {
                            rows.items = ReaderFeed.merged(rows.items, page.rows);
                            rows.notifyDataSetChanged();
                        }
                    });
                }
            } catch (IOException | JSONException | RuntimeException e) {
                show("Cannot reach the hub: " + why(e));
            }
            try {
                Thread.sleep(ReaderFeed.pollDelay(live));
            } catch (InterruptedException e) {
                return;
            }
        }
    }

    private static final class Page {
        List<ReaderFeed.Item> rows = new ArrayList<>();
        long last;
        boolean live;
    }

    /** The JSON route first; the HTML page on a hub without it. */
    private Page fetch(long session, long after) throws IOException, JSONException {
        Page page = new Page();
        if (!html) {
            Reply reply = call("GET", ReaderFeed.jsonPath(session, after), null, true);
            if (ReaderFeed.lacksJson(reply.code)) {
                html = true;
            } else {
                if (reply.code / 100 != 2) {
                    throw new IOException("HTTP " + reply.code);
                }
                JSONObject body = new JSONObject(reply.body);
                JSONArray messages = body.optJSONArray("messages"); // Go writes null for no messages
                if (messages == null) {
                    messages = new JSONArray();
                }
                List<ReaderFeed.Item> fresh = new ArrayList<>();
                for (int i = 0; i < messages.length(); i++) {
                    JSONObject m = messages.getJSONObject(i);
                    fresh.add(ReaderFeed.fromMessage(m.getLong("id"), text(m, "role"), text(m, "kind"),
                            m.optBoolean("meta"), text(m, "text"), text(m, "tool_name"),
                            text(m, "tool_use_id"), text(m, "tool_input"), m.optBoolean("is_error")));
                }
                page.rows = ReaderFeed.merged(new ArrayList<>(), fresh);
                page.last = body.optLong("last_id", 0);
                page.live = body.optBoolean("live");
                return page;
            }
        }
        Reply reply = call("GET", ReaderFeed.path(session, after), null);
        page.rows = ReaderFeed.parse(reply.body);
        page.last = reply.lastId;
        page.live = reply.live;
        return page;
    }

    /** optString gives the text "null" for a JSON null. */
    private static String text(JSONObject m, String key) {
        return m.isNull(key) ? "" : m.optString(key, "");
    }

    private void show(String message) {
        Thread self = Thread.currentThread();
        activity.runOnUiThread(() -> {
            if (self != worker) {
                return;
            }
            status.setText(message);
            status.setVisibility(VISIBLE);
        });
    }

    /** Some errors have no message. */
    private static String why(Exception e) {
        String message = e.getMessage();
        return message == null || message.isEmpty() ? e.getClass().getSimpleName() : message;
    }

    /** The transcript of the terminal: session_id in GET /api/terminals, or 0. */
    private long sessionOf() throws IOException, JSONException {
        JSONArray all = new JSONArray(call("GET", "/api/terminals", null).body);
        for (int i = 0; i < all.length(); i++) {
            JSONObject t = all.getJSONObject(i);
            if (t.optLong("id") == terminal) {
                return t.optLong("session_id", 0);
            }
        }
        return 0;
    }

    /** The text and Enter, as the hub's workspace page sends them. Null when it went, else why not. */
    private String sendText(String text) {
        try {
            JSONObject body = new JSONObject().put("text", text).put("keys", new JSONArray().put("Enter"));
            call("POST", "/api/terminals/" + terminal + "/send", body.toString());
            return null;
        } catch (SocketTimeoutException e) {
            // The hub can have sent it: a second send could type it twice.
            return "No answer from the hub. Your text is still here. Check the terminal before you send it again.";
        } catch (IOException | JSONException e) {
            return "Not sent. Your text is still here. " + why(e); // never null: null means sent
        }
    }

    private static final class Reply {
        int code;
        String body;
        long lastId;
        boolean live;
    }

    /** One request to the open hub, as HubProbe asks: no proxy, no redirect, a size limit. */
    private Reply call(String method, String path, String json) throws IOException {
        return call(method, path, json, false);
    }

    /** {@code anyStatus}: give an error status to the caller, which can try another route. */
    private Reply call(String method, String path, String json, boolean anyStatus) throws IOException {
        HttpURLConnection call = (HttpURLConnection) new URL(origin + path).openConnection(Proxy.NO_PROXY);
        try {
            call.setConnectTimeout(TIMEOUT_MILLIS);
            // A send waits longer than the hub's own 20 s for the terminal.
            call.setReadTimeout(json != null ? SEND_TIMEOUT_MILLIS : TIMEOUT_MILLIS);
            call.setInstanceFollowRedirects(false);
            call.setUseCaches(false);
            call.setRequestMethod(method);
            if (json != null) {
                call.setDoOutput(true);
                call.setRequestProperty("Content-Type", "application/json");
                try (OutputStream out = call.getOutputStream()) {
                    out.write(json.getBytes(StandardCharsets.UTF_8));
                }
            }
            int code = call.getResponseCode();
            if (code / 100 != 2) {
                if (!anyStatus) {
                    throw new IOException("HTTP " + code);
                }
                Reply failed = new Reply();
                failed.code = code;
                failed.body = "";
                return failed;
            }
            ByteArrayOutputStream body = new ByteArrayOutputStream();
            try (InputStream in = call.getInputStream()) {
                byte[] part = new byte[16384];
                for (int n = in.read(part); n >= 0; n = in.read(part)) {
                    body.write(part, 0, n);
                    if (body.size() > MAX_REPLY) {
                        throw new IOException("The reply is too large.");
                    }
                }
            }
            Reply reply = new Reply();
            reply.code = code;
            reply.body = new String(body.toByteArray(), StandardCharsets.UTF_8);
            try {
                reply.lastId = Long.parseLong(String.valueOf(call.getHeaderField("X-Last-Id")));
            } catch (NumberFormatException e) {
                reply.lastId = 0;
            }
            reply.live = "true".equals(call.getHeaderField("X-Live"));
            return reply;
        } finally {
            call.disconnect();
        }
    }

    private final class Rows extends BaseAdapter {
        List<ReaderFeed.Item> items = new ArrayList<>();

        @Override
        public int getCount() {
            return items.size();
        }

        @Override
        public Object getItem(int position) {
            return items.get(position);
        }

        @Override
        public long getItemId(int position) {
            return items.get(position).id;
        }

        @Override
        public boolean hasStableIds() {
            return true;
        }

        @Override
        public View getView(int position, View reuse, ViewGroup parent) {
            TextView view = reuse instanceof TextView ? (TextView) reuse : new TextView(activity);
            ReaderFeed.Item row = items.get(position);
            view.setTextColor(color(R.color.text));
            view.setTextSize(15);
            view.setTextIsSelectable(false);
            view.setPadding(dp(12), dp(6), dp(12), dp(6));
            view.setBackgroundColor(row.kind.equals("user") ? color(R.color.card) : Color.TRANSPARENT);
            view.setText(text(row));
            return view;
        }
    }

    private CharSequence text(ReaderFeed.Item row) {
        SpannableStringBuilder out = new SpannableStringBuilder();
        switch (row.kind) {
            case "user":
                append(out, "❯ ", new StyleSpan(Typeface.BOLD), new ForegroundColorSpan(color(R.color.accent)));
                out.append(row.text);
                return out;
            case "assistant":
                for (ReaderFeed.Block block : row.blocks) {
                    if (out.length() > 0) {
                        out.append("\n\n");
                    }
                    if (block.kind.equals("heading")) {
                        append(out, block.text, new StyleSpan(Typeface.BOLD), new RelativeSizeSpan(1.15f));
                    } else if (block.kind.equals("code")) {
                        code(out, block.text, false);
                    } else {
                        for (String[] part : ReaderFeed.inline(block.text)) {
                            if (part[0].equals("b")) {
                                append(out, part[1], new StyleSpan(Typeface.BOLD));
                            } else if (part[0].equals("code")) {
                                append(out, part[1], new TypefaceSpan("monospace"),
                                        new BackgroundColorSpan(color(R.color.card)));
                            } else {
                                out.append(part[1]);
                            }
                        }
                    }
                }
                return out;
            default:
                break;
        }
        boolean isOpen = open.contains(row.id);
        String line;
        switch (row.kind) {
            case "tool":
                line = ReaderFeed.toolLine(row);
                break;
            case "result":
                line = "Result: " + firstLine(row.text);
                break;
            case "thinking":
                line = "Thinking…";
                break;
            default:
                line = "Context: " + firstLine(row.text);
                break;
        }
        append(out, (isOpen ? "▾ " : "▸ ") + line,
                new ForegroundColorSpan(row.failed ? Color.rgb(0xF8, 0x71, 0x71) : color(R.color.muted)));
        // The body is made only when the row is open.
        if (isOpen) {
            if (row.kind.equals("tool")) {
                code(out.append("\n"), row.text, false);
                if (row.output != null) {
                    code(out.append("\n"), row.output, row.failed);
                }
            } else {
                code(out.append("\n"), row.text, row.failed);
            }
        }
        return out;
    }

    /** Long output is cut: the terminal has all of it. */
    private void code(SpannableStringBuilder out, String text, boolean failed) {
        String shown = text.isEmpty() ? "(no output)" : text.length() > CODE_LIMIT
                ? text.substring(0, CODE_LIMIT) + "\n… (" + (text.length() - CODE_LIMIT) + " more characters)" : text;
        append(out, shown, new TypefaceSpan("monospace"), new RelativeSizeSpan(0.85f),
                new BackgroundColorSpan(Color.rgb(0x0D, 0x11, 0x17)),
                new ForegroundColorSpan(failed ? Color.rgb(0xF8, 0x71, 0x71) : color(R.color.text)));
    }

    private static void append(SpannableStringBuilder out, String text, Object... spans) {
        int start = out.length();
        out.append(text);
        for (Object span : spans) {
            out.setSpan(span, start, out.length(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
        }
    }

    private static String firstLine(String text) {
        int end = text.indexOf('\n');
        return end < 0 ? text : text.substring(0, end);
    }

    private int color(int id) {
        return getResources().getColor(id, activity.getTheme());
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }
}
