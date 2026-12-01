package app.llmbrain.hub.mobile;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.DownloadManager;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.Insets;
import android.graphics.Rect;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.inputmethod.InputMethodManager;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.URLUtil;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** The hub list, or the pages of one hub. The hub's own pages have a phone layout; the app adds a small bar. */
public final class MainActivity extends Activity {
    private static final int PICK_FILES = 1;

    private LinearLayout root;
    private WebView web;
    private String hub;               // the address in use; the link rules apply to it
    private List<String> addresses;   // every address of the open hub
    private String node;              // the node name the hub answered with
    private TextView hostName;
    private int opened;               // changes with each hub, so a late check is dropped
    private boolean checking;
    private ValueCallback<Uri[]> fileCallback;
    private final EdgeSwipe edgeSwipe = new EdgeSwipe();
    private String touchScroll;       // the terminal's touch scroll script, from the APK
    private ReaderScreen reader;      // the Reader over the terminal page, or null
    private long readerTerminal;
    private final Map<String, String> drafts = new HashMap<>(); // unsent Reader text per hub and terminal
    /** A session picked in the workspace does not load a page, so the app looks at the workspace each second. */
    private final Handler workspaceWatch = new Handler(Looper.getMainLooper());
    private final Runnable lookAtWorkspace = this::lookAtWorkspace;
    private long dismissed; // the terminal whose Reader back closed on the workspace
    private boolean resumed;  // the Reader polls only while the app is in front
    private final Set<String> pendingSends = new HashSet<>(); // Reader sends under way, by draft key
    private boolean listAsked; // back loaded the session list, and it has not come yet
    /** Saved drafts stay small: Android drops the saved state of an activity that passes about 1 MB. */
    private static final int SAVED_DRAFT_CHARS = 64 * 1024;
    private Button mode;              // Reader or Terminal

    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        // Unsent Reader text survives a new activity (a rotation, or the system's restart of the app).
        String[] keys = saved == null ? null : saved.getStringArray("draftKeys");
        String[] texts = saved == null ? null : saved.getStringArray("draftTexts");
        if (keys != null && texts != null && keys.length == texts.length) {
            for (int i = 0; i < keys.length; i++) {
                drafts.put(keys[i], texts[i]);
            }
        }
        root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(color(R.color.background));
        // Android 15 draws under the system bars and the keyboard. Keep the pages clear of them.
        root.setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                Insets safe = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.ime()
                        | WindowInsets.Type.displayCutout());
                view.setPadding(safe.left, safe.top, safe.right, safe.bottom);
                return WindowInsets.CONSUMED;
            }
            view.setPadding(insets.getSystemWindowInsetLeft(), insets.getSystemWindowInsetTop(),
                    insets.getSystemWindowInsetRight(), insets.getSystemWindowInsetBottom());
            return insets.consumeSystemWindowInsets();
        });
        setContentView(root);
        root.addOnLayoutChangeListener((view, l, t, r, b, oldL, oldT, oldR, oldB) -> excludeEdge());
        applyPreset();

        String open = prefs().getString("openHub", "");
        if (open.isEmpty()) {
            showList("");
        } else {
            openHub(open, saved);
        }
    }

    private SharedPreferences prefs() {
        return getSharedPreferences("hubs", MODE_PRIVATE);
    }

    /**
     * A local build can ship its hubs in assets/hubs.txt; release files contain none. It is applied once for each
     * new content of the file, so a hub that a person removes stays removed.
     */
    private void applyPreset() {
        String file;
        try (InputStream in = getAssets().open("hubs.txt")) {
            file = new String(readAll(in), StandardCharsets.UTF_8);
        } catch (IOException e) {
            return; // no preset in this build
        }
        if (file.equals(prefs().getString("appliedPreset", ""))) {
            return;
        }
        List<List<String>> hubs = HubAddress.preset(file, savedHubs());
        if (hubs != null) {
            saveHubs(hubs);
            prefs().edit().putString("appliedPreset", file).apply();
        }
    }

    private List<List<String>> savedHubs() {
        return HubAddress.decodeHubs(prefs().getString("list", ""));
    }

    private void saveHubs(List<List<String>> hubs) {
        prefs().edit().putString("list", HubAddress.encodeHubs(hubs)).apply();
    }

    private void dropWeb() {
        closeReader();
        if (fileCallback != null) {
            fileCallback.onReceiveValue(null);
            fileCallback = null;
        }
        if (web != null) {
            root.removeView(web);
            web.destroy();
            web = null;
        }
    }

    private void showList(String problem) {
        dropWeb();
        hub = null;
        addresses = null;
        opened++;
        root.removeAllViews();
        LinearLayout list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        int pad = dp(20);
        list.setPadding(pad, pad, pad, pad);

        TextView title = text("Brain Hub", 28);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        list.addView(title);
        list.addView(muted(text("Connect Tailscale first. The app opens only tailnet and loopback addresses. "
                + "For one hub with several addresses, put a space between them. "
                + "The app uses another one if one fails.", 14)));
        EditText address = new EditText(this);
        address.setHint("http://your-mac.your-tailnet.ts.net:8787");
        address.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI
                | InputType.TYPE_TEXT_FLAG_MULTI_LINE);
        address.setMaxLines(4);
        address.setHorizontallyScrolling(false);
        list.addView(address);
        TextView error = text(problem, 14);
        error.setTextColor(Color.rgb(0xF8, 0x71, 0x71));
        Button open = button("Open hub");
        open.setOnClickListener(v -> {
            try {
                List<String> added = HubAddress.parseList(address.getText().toString());
                saveHubs(HubAddress.adding(added, savedHubs()));
                openHub(added.get(0), null);
            } catch (IllegalArgumentException e) {
                error.setText(e.getMessage());
            }
        });
        list.addView(open);
        list.addView(error);

        List<List<String>> hubs = savedHubs();
        if (!hubs.isEmpty()) {
            TextView saved = muted(text("Saved hubs (hold one to remove it)", 14));
            saved.setPadding(0, dp(20), 0, dp(6));
            list.addView(saved);
        }
        for (List<String> saved : hubs) {
            String first = saved.get(0);
            Button entry = button(saved.size() > 1 ? first + " (+" + (saved.size() - 1) + " more)" : first);
            entry.setOnClickListener(v -> openHub(first, null));
            entry.setOnLongClickListener(v -> {
                new AlertDialog.Builder(this)
                        .setMessage("Remove " + first + "?")
                        .setNegativeButton("Cancel", null)
                        .setPositiveButton("Remove", (dialog, which) -> {
                            List<List<String>> left = savedHubs();
                            left.removeIf(h -> h.get(0).equals(first));
                            saveHubs(left);
                            showList("");
                        })
                        .show();
                return true;
            });
            list.addView(entry);
        }
        ScrollView scroll = new ScrollView(this);
        scroll.addView(list);
        root.addView(scroll, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT));
    }

    /** {@code first} names a saved hub. */
    private void openHub(String first, Bundle state) {
        List<String> found = null;
        for (List<String> saved : savedHubs()) {
            if (saved.get(0).equals(first)) {
                found = saved;
                break;
            }
        }
        if (found == null) {
            showList("");
            return;
        }
        dropWeb();
        root.removeAllViews();
        dismissed = 0;
        listAsked = false;
        addresses = found;
        node = null;
        checking = false;
        opened++;
        prefs().edit().putString("openHub", first).apply();

        LinearLayout bar = new LinearLayout(this);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        bar.setBackgroundColor(color(R.color.card));
        Button hubs = button("Hubs");
        hubs.setOnClickListener(v -> {
            prefs().edit().remove("openHub").apply();
            showList("");
        });
        hostName = muted(text("", 13));
        hostName.setGravity(Gravity.CENTER);
        hostName.setSingleLine(true);
        Button reload = button("Reload");
        reload.setOnClickListener(v -> {
            if (addresses.size() > 1) {
                check(Reason.RELOAD, null);
            } else if (web != null) {
                web.reload();
            }
        });
        mode = button("Reader");
        mode.setOnClickListener(v -> toggleReader());
        bar.addView(hubs);
        bar.addView(hostName, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        bar.addView(mode);
        bar.addView(reload);
        root.addView(bar);

        // A restored page keeps the address it had.
        String restored = state == null ? null : state.getString("address");
        if (restored != null && addresses.contains(restored)) {
            node = state.getString("node");
            showPage(restored, restored + HubAddress.START, state);
        } else if (addresses.size() > 1) {
            hostName.setText("Connecting\u2026");
            check(Reason.OPEN, null);
        } else {
            showPage(first, first + HubAddress.START, null);
        }
    }

    /** Load a page from one address of the open hub, in a new web view. */
    private void showPage(String address, String url, Bundle state) {
        dropWeb();
        hub = address;
        hostName.setText(Uri.parse(address).getHost());
        web = newWebView();
        root.addView(web, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        if (state == null || web.restoreState(state) == null) {
            web.loadUrl(url);
        }
    }

    private enum Reason { OPEN, RELOAD, RESUME, FAILED }

    private void giveUp(String why) {
        prefs().edit().remove("openHub").apply();
        showList("Cannot reach the hub: " + why + ". Check that Tailscale is connected.");
    }

    /** Ask each address, then move to another one only if the address in use does not answer. */
    private void check(Reason reason, String why) {
        if (checking) {
            // The check that runs can still move the page. A failed page must not stay silent.
            if (reason == Reason.FAILED) {
                Toast.makeText(this, "The page did not load. Tap Reload.", Toast.LENGTH_LONG).show();
            }
            return;
        }
        checking = true;
        final int forHub = opened;
        final List<String> asked = Collections.unmodifiableList(addresses);
        new Thread(() -> {
            List<HubAddress.Answer> answers = HubProbe.ask(asked);
            runOnUiThread(() -> {
                if (forHub != opened || isDestroyed()) {
                    return;
                }
                checking = false;
                HubAddress.Answer best =
                        HubAddress.choose(answers, asked.get(0), node, reason == Reason.OPEN ? null : hub);
                if (best != null) {
                    node = best.node;
                    if (!best.address.equals(hub)) {
                        String page = web == null ? null : web.getUrl();
                        showPage(best.address, HubAddress.moved(page, hub, best.address), null);
                        return;
                    }
                }
                switch (reason) {
                    case OPEN:
                        // No address answers. The first one then shows the reason.
                        showPage(asked.get(0), asked.get(0) + HubAddress.START, null);
                        break;
                    case RELOAD:
                        if (web != null) {
                            web.reload();
                        }
                        break;
                    case FAILED:
                        giveUp(why);
                        break;
                    case RESUME:
                    default:
                        break;
                }
            });
        }).start();
    }

    private WebView newWebView() {
        WebView view = new WebView(this);
        // No white flash while a page loads.
        view.setBackgroundColor(color(R.color.background));
        WebSettings settings = view.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        // A link with target="_blank" then loads in this view, so the link rules apply to it.
        settings.setSupportMultipleWindows(false);

        final String origin = hub; // shouldInterceptRequest runs on another thread
        view.setWebViewClient(new WebViewClient() {
            @Override
            public WebResourceResponse shouldInterceptRequest(WebView v, WebResourceRequest request) {
                if (HubAddress.blocksPage(request.getUrl().toString(), origin, request.isForMainFrame())) {
                    return new WebResourceResponse("text/plain", "utf-8", 403, "Blocked", null,
                            new ByteArrayInputStream("This page is not on your hub.".getBytes(StandardCharsets.UTF_8)));
                }
                return null;
            }

            @Override
            public void onPageFinished(WebView v, String url) {
                // The script itself checks that the page is a terminal, and runs once on each page.
                String script = touchScroll();
                if (script != null && HubAddress.decide(url, origin) == HubAddress.Link.INSIDE) {
                    v.evaluateJavascript(script, null);
                }
                // One choice for all sessions on this device; the Reader is the default (owner, 2026-12-01).
                String path = Uri.parse(url).getPath();
                if (v == web && reader == null && prefs().getBoolean("readerMode", true)
                        && ReaderFeed.terminalOf(path) > 0) {
                    showReader(false);
                }
                // The session list came, or the person went on to a session: back works as usual again.
                if (v == web && (HubAddress.START.equals(path) || ReaderFeed.terminalOf(path) > 0)) {
                    listAsked = false;
                }
                if (v == web && HubAddress.START.equals(path)) {
                    watchWorkspace(); // `dismissed` stays: back from a session comes here
                }
            }

            @Override
            public void onPageStarted(WebView v, String url, Bitmap icon) {
                // The Reader shows one terminal. Another page closes it.
                if (v == web && reader != null && ReaderFeed.terminalOf(Uri.parse(url).getPath()) != readerTerminal) {
                    closeReader();
                }
                // Android asks neither check above about the target of a redirected POST form.
                if (HubAddress.blocksPage(url, origin, true)) {
                    v.stopLoading();
                    v.post(() -> {
                        if (v == web) {
                            prefs().edit().remove("openHub").apply();
                            showList("The hub sent the app to a page that is not on the hub.");
                        }
                    });
                }
            }

            @Override
            public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest request) {
                String url = request.getUrl().toString();
                switch (HubAddress.decide(url, hub)) {
                    case INSIDE:
                        return false;
                    case EXTERNAL:
                        if (request.isForMainFrame()) {
                            openOutside(request.getUrl());
                        }
                        return true;
                    case BLOCK:
                    default:
                        return true;
                }
            }

            @Override
            public void onReceivedError(WebView v, WebResourceRequest request, WebResourceError error) {
                if (request.isForMainFrame()) {
                    String why = String.valueOf(error.getDescription());
                    v.post(() -> {
                        if (v == web) {
                            if (addresses.size() > 1) {
                                check(Reason.FAILED, why);
                            } else {
                                giveUp(why);
                            }
                        }
                    });
                }
            }

            @Override
            public boolean onRenderProcessGone(WebView v, RenderProcessGoneDetail detail) {
                v.post(() -> {
                    if (v == web) {
                        showList("The page stopped. Open the hub again.");
                    }
                });
                return true;
            }
        });

        // The default WebChromeClient shows alert, confirm and prompt. Only the file field needs code.
        view.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onShowFileChooser(WebView v, ValueCallback<Uri[]> callback, FileChooserParams params) {
                if (fileCallback != null) {
                    fileCallback.onReceiveValue(null);
                }
                fileCallback = callback;
                Intent pick = params.createIntent();
                if (params.getMode() == FileChooserParams.MODE_OPEN_MULTIPLE) {
                    pick.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
                }
                try {
                    startActivityForResult(pick, PICK_FILES);
                } catch (ActivityNotFoundException e) {
                    fileCallback = null;
                    return false;
                }
                return true;
            }
        });

        view.setDownloadListener((url, agent, disposition, type, length) -> {
            if (!url.startsWith("http") || HubAddress.decide(url, hub) != HubAddress.Link.INSIDE) {
                Toast.makeText(this, "This file cannot be saved.", Toast.LENGTH_SHORT).show();
                return;
            }
            String file = URLUtil.guessFileName(url, disposition, type);
            try {
                DownloadManager.Request request = new DownloadManager.Request(Uri.parse(url))
                        .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                        .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, file);
                getSystemService(DownloadManager.class).enqueue(request);
                Toast.makeText(this, "Saving " + file + " to Downloads", Toast.LENGTH_SHORT).show();
            } catch (RuntimeException e) {
                // A bad file name, no storage, or a disabled download service.
                Toast.makeText(this, "This file cannot be saved.", Toast.LENGTH_SHORT).show();
            }
        });
        return view;
    }

    /**
     * The terminal on the page: /terminals/N, or the focused pane of the workspace.
     * shortcut: reads the workspace's own saved state (workspace.js, key llmb.workspace.v1); ask the hub for a
     * page API if that key changes.
     */
    private static final String SHOWN_TERMINAL = "(function () {"
            + "var m = /^\\/terminals\\/(\\d+)$/.exec(location.pathname); if (m) return +m[1];"
            + "if (location.pathname !== '" + HubAddress.START + "') return 0;"
            + "try { var s = JSON.parse(localStorage.getItem('llmb.workspace.v1') || '{}'), id = s.slots && s.slots[s.focus | 0];"
            + " if (/^\\d+$/.test(String(id))) return +id; } catch (e) {} return 0; })()";

    /** Terminal to Reader and back, in one tap. The choice is for all sessions on this device. */
    private void toggleReader() {
        if (reader != null) {
            closeReader();
            prefs().edit().putBoolean("readerMode", false).apply();
            return;
        }
        prefs().edit().putBoolean("readerMode", true).apply();
        dismissed = 0;
        showReader(true);
        watchWorkspace();
    }

    private void watchWorkspace() {
        workspaceWatch.removeCallbacks(lookAtWorkspace);
        workspaceWatch.postDelayed(lookAtWorkspace, 500);
    }

    /**
     * On the workspace, the Reader opens for the session that the person picks there, when the Reader is the
     * choice. The workspace writes its state some time after the page loads, and a pick loads no page.
     */
    private void lookAtWorkspace() {
        WebView page = web;
        if (page == null || isFinishing() || !HubAddress.START.equals(Uri.parse(String.valueOf(page.getUrl())).getPath())) {
            return; // another page: its load starts the watch again when it is the workspace
        }
        // No watch while a Reader is open or Terminal is the choice: closeReader and toggleReader start it again.
        if (reader != null || !prefs().getBoolean("readerMode", true)) {
            return;
        }
        page.evaluateJavascript(SHOWN_TERMINAL, value -> {
            long terminal = parseTerminal(value);
            if (page == web && ReaderFeed.opensOnWorkspace(prefs().getBoolean("readerMode", true), reader != null,
                    terminal, dismissed)) {
                openReader(terminal);
            }
        });
        workspaceWatch.postDelayed(lookAtWorkspace, 1000);
    }

    private static long parseTerminal(String value) {
        try {
            return Long.parseLong(value == null ? "" : value.replace("\"", ""));
        } catch (NumberFormatException e) {
            return 0;
        }
    }

    /** The Reader for the terminal on the page. {@code asked}: the person tapped, so say when there is none. */
    private void showReader(boolean asked) {
        if (web == null) {
            return;
        }
        WebView page = web;
        page.evaluateJavascript(SHOWN_TERMINAL, value -> {
            long terminal = parseTerminal(value);
            if (page != web || reader != null) {
                return;
            }
            if (terminal <= 0) {
                if (asked) {
                    Toast.makeText(this, "Open a terminal first.", Toast.LENGTH_SHORT).show();
                }
                return;
            }
            openReader(terminal);
        });
    }

    /** The web view stays under the Reader, so its terminal keeps its connection. */
    private void openReader(long terminal) {
        closeReader();
        reader = new ReaderScreen(this, hub, terminal, drafts, pendingSends,
                addresses.get(0) + "#" + terminal, this::sent);
        readerTerminal = terminal;
        web.setVisibility(View.GONE);
        root.addView(reader, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        if (resumed) {
            reader.start(); // else onResume starts it
        }
        mode.setText("Terminal");
    }

    private void closeReader() {
        if (reader == null) {
            return;
        }
        reader.stop();
        drafts.put(addresses.get(0) + "#" + readerTerminal, reader.draft());
        root.removeView(reader);
        reader = null;
        readerTerminal = 0;
        if (web != null) {
            web.setVisibility(View.VISIBLE);
        }
        if (mode != null) {
            mode.setText("Reader");
        }
        if (web != null) {
            watchWorkspace(); // it stops at once on a page that is not the workspace
        }
    }

    /** A text went. A Reader that opened again while it went must not keep it in its input box. */
    private void sent(String key, String text, String problem) {
        pendingSends.remove(key);
        if (problem == null && text.equals(drafts.get(key))) {
            drafts.remove(key);
        }
        if (reader != null && key.equals(reader.draftKey())) {
            reader.finished(text, problem);
        }
    }

    /** The swipe on the terminal scrolls its history. Null when the build has no script. */
    private String touchScroll() {
        if (touchScroll == null) {
            try (InputStream in = getAssets().open("touch-scroll.js")) {
                touchScroll = new String(readAll(in), StandardCharsets.UTF_8);
            } catch (IOException e) {
                touchScroll = "";
            }
        }
        return touchScroll.isEmpty() ? null : touchScroll;
    }

    private static byte[] readAll(InputStream in) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        byte[] part = new byte[4096];
        for (int n = in.read(part); n >= 0; n = in.read(part)) {
            bytes.write(part, 0, n);
        }
        return bytes.toByteArray();
    }

    private void openOutside(Uri url) {
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, url).addCategory(Intent.CATEGORY_BROWSABLE));
        } catch (ActivityNotFoundException e) {
            Toast.makeText(this, "No app can open this link.", Toast.LENGTH_SHORT).show();
        }
    }

    @Override
    protected void onActivityResult(int code, int result, Intent data) {
        super.onActivityResult(code, result, data);
        if (code != PICK_FILES || fileCallback == null) {
            return;
        }
        Uri[] files = null;
        if (result == RESULT_OK && data != null) {
            ClipData many = data.getClipData();
            if (many != null) {
                files = new Uri[many.getItemCount()];
                for (int i = 0; i < files.length; i++) {
                    files[i] = many.getItemAt(i).getUri();
                }
            } else if (data.getData() != null) {
                files = new Uri[] {data.getData()};
            }
        }
        fileCallback.onReceiveValue(files);
        fileCallback = null;
    }

    /** The system back gesture and button, and the edge swipe. False when no hub is open. */
    private boolean back() {
        if (addresses == null) {
            return false;
        }
        // One swipe also closes the keyboard; the system's own back would take two.
        InputMethodManager keyboard = getSystemService(InputMethodManager.class);
        if (keyboard != null) {
            keyboard.hideSoftInputFromWindow(root.getWindowToken(), 0);
        }
        String url = web == null ? null : web.getUrl();
        String path = url == null ? null : Uri.parse(url).getPath();
        boolean onHub = url != null && HubAddress.decide(url, hub) == HubAddress.Link.INSIDE;
        switch (EdgeSwipe.step(onHub, HubAddress.START.equals(path), reader != null, listAsked)) {
            case CLOSE_READER:
                dismissed = readerTerminal; // the workspace watch must not open it again at once
                closeReader();
                break;
            case SESSION_LIST:
                long from = reader != null ? readerTerminal : ReaderFeed.terminalOf(path);
                closeReader();
                dismissed = from;
                listAsked = true;
                web.loadUrl(hub + HubAddress.START);
                break;
            case HUB_LIST:
            default:
                closeReader();
                prefs().edit().remove("openHub").apply();
                showList("");
                break;
        }
        return true;
    }

    /**
     * With gesture navigation the system owns the screen edge. Android lets the app take back at most 200 dp of
     * each edge's height: this strip, in the middle of the hub page, where a thumb swipes. There the app's
     * EdgeSwipe goes back, in one swipe also with the keyboard open.
     */
    private void excludeEdge() {
        float density = getResources().getDisplayMetrics().density;
        int top = root.getPaddingTop();
        int height = root.getHeight() - top - root.getPaddingBottom();
        float[] strip = EdgeSwipe.strip(height / density);
        root.setSystemGestureExclusionRects(web == null ? Collections.emptyList() : Collections.singletonList(new Rect(root.getPaddingLeft(),
                top + Math.round(strip[0] * density), root.getPaddingLeft() + Math.round(EdgeSwipe.EDGE * density),
                top + Math.round(strip[1] * density))));
    }

    @Override
    @SuppressWarnings("deprecation") // The target SDK is 35, which still calls this.
    public void onBackPressed() {
        if (!back()) {
            super.onBackPressed();
        }
    }

    /**
     * A swipe from the left screen edge goes back, also on the terminal. It is for three-button navigation: with
     * gesture navigation the system takes the edge first and calls onBackPressed. Other touches go to the page.
     */
    @Override
    public boolean dispatchTouchEvent(MotionEvent event) {
        float density = getResources().getDisplayMetrics().density;
        // Window coordinates: in split screen the app's left edge is not the screen's.
        float x = event.getX() / density;
        float y = event.getY() / density;
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
                if (web != null) {
                    edgeSwipe.down(x, y);
                } else {
                    edgeSwipe.cancel(); // on the hub list a swipe must not close the app
                }
                break;
            case MotionEvent.ACTION_MOVE:
                if (edgeSwipe.taken()) {
                    return true;
                }
                if (edgeSwipe.move(x, y)) {
                    // The page saw the touch start. It must see an end too.
                    MotionEvent cancel = MotionEvent.obtain(event);
                    cancel.setAction(MotionEvent.ACTION_CANCEL);
                    super.dispatchTouchEvent(cancel);
                    cancel.recycle();
                    return true;
                }
                break;
            case MotionEvent.ACTION_POINTER_DOWN:
            case MotionEvent.ACTION_POINTER_UP:
                if (edgeSwipe.taken()) {
                    edgeSwipe.otherFinger();
                    return true;
                }
                edgeSwipe.otherFinger();
                break;
            case MotionEvent.ACTION_UP:
                if (edgeSwipe.taken()) {
                    if (edgeSwipe.up(x, y)) {
                        back();
                    }
                    return true;
                }
                edgeSwipe.cancel();
                break;
            case MotionEvent.ACTION_CANCEL:
                boolean taken = edgeSwipe.taken();
                edgeSwipe.cancel();
                if (taken) {
                    return true; // the page got its cancel already
                }
                break;
            default:
                if (edgeSwipe.taken()) {
                    return true;
                }
                break;
        }
        return super.dispatchTouchEvent(event);
    }

    @Override
    protected void onPause() {
        super.onPause();
        resumed = false;
        if (reader != null) {
            reader.stop();
        }
        workspaceWatch.removeCallbacks(lookAtWorkspace);
    }

    @Override
    protected void onResume() {
        super.onResume();
        resumed = true;
        if (reader != null) {
            reader.start();
        }
        if (web != null) {
            watchWorkspace(); // it stops at once on a page that is not the workspace
        }
        // The network can change while the app is not on the screen.
        if (web != null && addresses != null && addresses.size() > 1) {
            check(Reason.RESUME, null);
        }
    }

    @Override
    protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        if (reader != null) {
            drafts.put(addresses.get(0) + "#" + readerTerminal, reader.draft());
        }
        List<String> keys = new ArrayList<>();
        List<String> texts = new ArrayList<>();
        int size = 0;
        for (Map.Entry<String, String> draft : drafts.entrySet()) {
            String text = draft.getValue();
            if (text.isEmpty() || size + text.length() > SAVED_DRAFT_CHARS) {
                continue; // shortcut: a draft past the limit is not saved; it stays while the activity lives
            }
            size += text.length();
            keys.add(draft.getKey());
            texts.add(text);
        }
        out.putStringArray("draftKeys", keys.toArray(new String[0]));
        out.putStringArray("draftTexts", texts.toArray(new String[0]));
        if (web != null) {
            out.putString("address", hub);
            out.putString("node", node);
            web.saveState(out);
        }
    }

    @Override
    protected void onDestroy() {
        dropWeb();
        super.onDestroy();
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private TextView text(String value, int size) {
        TextView view = new TextView(this);
        view.setText(value);
        view.setTextSize(size);
        view.setPadding(0, dp(6), 0, dp(6));
        return view;
    }

    private int color(int id) {
        return getResources().getColor(id, getTheme());
    }

    private TextView muted(TextView view) {
        view.setTextColor(color(R.color.muted));
        return view;
    }

    private Button button(String label) {
        Button view = new Button(this);
        view.setText(label);
        view.setAllCaps(false);
        return view;
    }
}
