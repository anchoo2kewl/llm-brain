package app.llmbrain.hub.mobile;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.DownloadManager;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.graphics.Insets;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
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
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/** The hub list, or the pages of one hub. The hub's own pages have a phone layout; the app adds a small bar. */
public final class MainActivity extends Activity {
    private static final int PICK_FILES = 1;

    private LinearLayout root;
    private WebView web;
    private String hub;
    private ValueCallback<Uri[]> fileCallback;

    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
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

    private List<String> savedHubs() {
        List<String> out = new ArrayList<>();
        for (String line : prefs().getString("list", "").split("\n")) {
            if (!line.isEmpty()) {
                out.add(line);
            }
        }
        return out;
    }

    private void saveHubs(List<String> hubs) {
        prefs().edit().putString("list", String.join("\n", hubs)).apply();
    }

    private void dropWeb() {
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
        root.removeAllViews();
        LinearLayout list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        int pad = dp(20);
        list.setPadding(pad, pad, pad, pad);

        list.addView(text("Brain Hub", 24));
        list.addView(text("Connect Tailscale first. The app opens only tailnet and loopback addresses.", 14));
        EditText address = new EditText(this);
        address.setHint("http://your-mac.your-tailnet.ts.net:8787");
        address.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        address.setSingleLine(true);
        list.addView(address);
        TextView error = text(problem, 14);
        error.setTextColor(Color.rgb(210, 60, 60));
        Button open = button("Open hub");
        open.setOnClickListener(v -> {
            try {
                String origin = HubAddress.validate(address.getText().toString());
                List<String> hubs = savedHubs();
                hubs.remove(origin);
                hubs.add(0, origin);
                saveHubs(hubs);
                openHub(origin, null);
            } catch (IllegalArgumentException e) {
                error.setText(e.getMessage());
            }
        });
        list.addView(open);
        list.addView(error);

        if (!savedHubs().isEmpty()) {
            list.addView(text("Saved hubs (hold one to remove it)", 14));
        }
        for (String origin : savedHubs()) {
            Button entry = button(origin);
            entry.setOnClickListener(v -> openHub(origin, null));
            entry.setOnLongClickListener(v -> {
                new AlertDialog.Builder(this)
                        .setMessage("Remove " + origin + "?")
                        .setNegativeButton("Cancel", null)
                        .setPositiveButton("Remove", (dialog, which) -> {
                            List<String> hubs = savedHubs();
                            hubs.remove(origin);
                            saveHubs(hubs);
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

    private void openHub(String saved, Bundle state) {
        String origin;
        try {
            origin = HubAddress.validate(saved);
        } catch (IllegalArgumentException e) {
            showList(e.getMessage());
            return;
        }
        dropWeb();
        root.removeAllViews();
        hub = origin;
        prefs().edit().putString("openHub", origin).apply();

        LinearLayout bar = new LinearLayout(this);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        Button hubs = button("Hubs");
        hubs.setOnClickListener(v -> {
            prefs().edit().remove("openHub").apply();
            showList("");
        });
        TextView name = text(Uri.parse(origin).getHost(), 12);
        name.setGravity(Gravity.CENTER);
        name.setSingleLine(true);
        Button reload = button("Reload");
        reload.setOnClickListener(v -> {
            if (web != null) {
                web.reload();
            }
        });
        bar.addView(hubs);
        bar.addView(name, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        bar.addView(reload);
        root.addView(bar);

        web = newWebView();
        root.addView(web, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        if (state == null || web.restoreState(state) == null) {
            web.loadUrl(origin + "/");
        }
    }

    private WebView newWebView() {
        WebView view = new WebView(this);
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
                            prefs().edit().remove("openHub").apply();
                            showList("Cannot reach the hub: " + why + ". Check that Tailscale is connected.");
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

    @Override
    @SuppressWarnings("deprecation") // The target SDK is 35, which still calls this.
    public void onBackPressed() {
        if (web != null && web.canGoBack()) {
            web.goBack();
        } else if (web != null) {
            prefs().edit().remove("openHub").apply();
            showList("");
        } else {
            super.onBackPressed();
        }
    }

    @Override
    protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        if (web != null) {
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

    private Button button(String label) {
        Button view = new Button(this);
        view.setText(label);
        view.setAllCaps(false);
        return view;
    }
}
