package app.llmbrain.hub.mobile

import android.app.Activity
import android.app.AlertDialog
import android.app.DownloadManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Rect
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.URLUtil
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.nio.charset.StandardCharsets
import java.util.Collections

/** The hub list, or the pages of one hub. The hub's own pages have a phone layout; the app adds a small bar. */
class MainActivity : Activity() {
    private lateinit var root: LinearLayout
    private var web: WebView? = null
    private var hub: String? = null               // the address in use; the link rules apply to it
    private var addresses: List<String>? = null   // every address of the open hub
    private var node: String? = null              // the node name the hub answered with
    private lateinit var hostName: TextView
    private var opened = 0                        // changes with each hub, so a late check is dropped
    private var checking = false
    private var fileCallback: ValueCallback<Array<Uri>>? = null
    private val edgeSwipe = EdgeSwipe()
    private var touchScroll: String? = null       // the terminal's touch scroll script, from the APK
    private var reader: ReaderScreen? = null      // the Reader over the terminal page, or null
    private var readerTerminal = 0L
    private val drafts = HashMap<String, String>() // unsent Reader text per hub and terminal

    /** A session picked in the workspace does not load a page, so the app looks at the workspace each second. */
    private val workspaceWatch = Handler(Looper.getMainLooper())
    private val lookAtWorkspace = Runnable { lookAtWorkspace() }
    private var dismissed = 0L // the terminal whose Reader back closed on the workspace
    private var resumed = false  // the Reader polls only while the app is in front
    private val pendingSends = HashSet<String>() // Reader sends under way, by draft key
    private var listAsked = false // back loaded the session list, and it has not come yet
    private var mode: Button? = null              // Reader or Terminal

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        // Unsent Reader text survives a new activity (a rotation, or the system's restart of the app).
        val keys = saved?.getStringArray("draftKeys")
        val texts = saved?.getStringArray("draftTexts")
        if (keys != null && texts != null && keys.size == texts.size) {
            for (i in keys.indices) {
                drafts[keys[i]] = texts[i]
            }
        }
        root = LinearLayout(this)
        root.orientation = LinearLayout.VERTICAL
        root.setBackgroundColor(color(R.color.background))
        // Android 15 draws under the system bars and the keyboard. Keep the pages clear of them.
        root.setOnApplyWindowInsetsListener { view, insets ->
            if (Build.VERSION.SDK_INT >= 30) {
                val safe = insets.getInsets(
                    WindowInsets.Type.systemBars() or WindowInsets.Type.ime() or WindowInsets.Type.displayCutout(),
                )
                view.setPadding(safe.left, safe.top, safe.right, safe.bottom)
                return@setOnApplyWindowInsetsListener WindowInsets.CONSUMED
            }
            view.setPadding(
                insets.systemWindowInsetLeft, insets.systemWindowInsetTop,
                insets.systemWindowInsetRight, insets.systemWindowInsetBottom,
            )
            insets.consumeSystemWindowInsets()
        }
        setContentView(root)
        root.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> excludeEdge() }
        applyPreset()

        val open = prefs().getString("openHub", "") ?: ""
        if (open.isEmpty()) {
            showList("")
        } else {
            openHub(open, saved)
        }
    }

    private fun prefs(): SharedPreferences {
        return getSharedPreferences("hubs", MODE_PRIVATE)
    }

    /**
     * A local build can ship its hubs in assets/hubs.txt; release files contain none. It is applied once for each
     * new content of the file, so a hub that a person removes stays removed.
     */
    private fun applyPreset() {
        val file = try {
            assets.open("hubs.txt").use { String(readAll(it), StandardCharsets.UTF_8) }
        } catch (e: IOException) {
            return // no preset in this build
        }
        if (file == prefs().getString("appliedPreset", "")) {
            return
        }
        val hubs = HubAddress.preset(file, savedHubs())
        if (hubs != null) {
            saveHubs(hubs)
            prefs().edit().putString("appliedPreset", file).apply()
        }
    }

    private fun savedHubs(): List<List<String>> {
        return HubAddress.decodeHubs(prefs().getString("list", "") ?: "")
    }

    private fun saveHubs(hubs: List<List<String>>) {
        prefs().edit().putString("list", HubAddress.encodeHubs(hubs)).apply()
    }

    private fun dropWeb() {
        closeReader()
        val callback = fileCallback
        if (callback != null) {
            callback.onReceiveValue(null)
            fileCallback = null
        }
        val page = web
        if (page != null) {
            root.removeView(page)
            page.destroy()
            web = null
        }
    }

    private fun showList(problem: String) {
        dropWeb()
        hub = null
        addresses = null
        opened++
        root.removeAllViews()
        val list = LinearLayout(this)
        list.orientation = LinearLayout.VERTICAL
        val pad = dp(20)
        list.setPadding(pad, pad, pad, pad)

        val title = text("Brain Hub", 28)
        title.typeface = Typeface.DEFAULT_BOLD
        list.addView(title)
        list.addView(
            muted(
                text(
                    "Connect Tailscale first. The app opens only tailnet and loopback addresses. " +
                        "For one hub with several addresses, put a space between them. " +
                        "The app uses another one if one fails.",
                    14,
                ),
            ),
        )
        val address = EditText(this)
        address.hint = "http://your-mac.your-tailnet.ts.net:8787"
        address.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI or
            InputType.TYPE_TEXT_FLAG_MULTI_LINE
        address.maxLines = 4
        address.setHorizontallyScrolling(false)
        list.addView(address)
        val error = text(problem, 14)
        error.setTextColor(Color.rgb(0xF8, 0x71, 0x71))
        val open = button("Open hub")
        open.setOnClickListener {
            try {
                val added = HubAddress.parseList(address.text.toString())
                saveHubs(HubAddress.adding(added, savedHubs()))
                openHub(added[0], null)
            } catch (e: IllegalArgumentException) {
                error.text = e.message
            }
        }
        list.addView(open)
        list.addView(error)

        val hubs = savedHubs()
        if (hubs.isNotEmpty()) {
            val saved = muted(text("Saved hubs (hold one to remove it)", 14))
            saved.setPadding(0, dp(20), 0, dp(6))
            list.addView(saved)
        }
        for (saved in hubs) {
            val first = saved[0]
            val entry = button(if (saved.size > 1) first + " (+" + (saved.size - 1) + " more)" else first)
            entry.setOnClickListener { openHub(first, null) }
            entry.setOnLongClickListener {
                AlertDialog.Builder(this)
                    .setMessage("Remove $first?")
                    .setNegativeButton("Cancel", null)
                    .setPositiveButton("Remove") { _, _ ->
                        val left = savedHubs().toMutableList()
                        left.removeAll { it[0] == first }
                        saveHubs(left)
                        showList("")
                    }
                    .show()
                true
            }
            list.addView(entry)
        }
        val scroll = ScrollView(this)
        scroll.addView(list)
        root.addView(
            scroll,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
    }

    /** `first` names a saved hub. */
    private fun openHub(first: String, state: Bundle?) {
        val found = savedHubs().firstOrNull { it[0] == first }
        if (found == null) {
            showList("")
            return
        }
        dropWeb()
        root.removeAllViews()
        dismissed = 0
        listAsked = false
        addresses = found
        node = null
        checking = false
        opened++
        prefs().edit().putString("openHub", first).apply()

        val bar = LinearLayout(this)
        bar.gravity = Gravity.CENTER_VERTICAL
        bar.setBackgroundColor(color(R.color.card))
        val hubs = button("Hubs")
        hubs.setOnClickListener {
            prefs().edit().remove("openHub").apply()
            showList("")
        }
        hostName = muted(text("", 13))
        hostName.gravity = Gravity.CENTER
        hostName.setSingleLine(true)
        val reload = button("Reload")
        reload.setOnClickListener {
            if (addresses!!.size > 1) {
                check(Reason.RELOAD, null)
            } else {
                web?.reload()
            }
        }
        val toggle = button("Reader")
        mode = toggle
        toggle.setOnClickListener { toggleReader() }
        bar.addView(hubs)
        bar.addView(hostName, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        bar.addView(toggle)
        bar.addView(reload)
        root.addView(bar)

        // A restored page keeps the address it had.
        val restored = state?.getString("address")
        if (restored != null && found.contains(restored)) {
            node = state!!.getString("node")
            showPage(restored, restored + HubAddress.START, state)
        } else if (found.size > 1) {
            hostName.text = "Connecting…"
            check(Reason.OPEN, null)
        } else {
            showPage(first, first + HubAddress.START, null)
        }
    }

    /** Load a page from one address of the open hub, in a new web view. */
    private fun showPage(address: String, url: String, state: Bundle?) {
        dropWeb()
        hub = address
        hostName.text = Uri.parse(address).host
        val page = newWebView()
        web = page
        root.addView(page, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        if (state == null || page.restoreState(state) == null) {
            page.loadUrl(url)
        }
    }

    private enum class Reason { OPEN, RELOAD, RESUME, FAILED }

    private fun giveUp(why: String?) {
        prefs().edit().remove("openHub").apply()
        showList("Cannot reach the hub: $why. Check that Tailscale is connected.")
    }

    /** Ask each address, then move to another one only if the address in use does not answer. */
    private fun check(reason: Reason, why: String?) {
        if (checking) {
            // The check that runs can still move the page. A failed page must not stay silent.
            if (reason == Reason.FAILED) {
                Toast.makeText(this, "The page did not load. Tap Reload.", Toast.LENGTH_LONG).show()
            }
            return
        }
        checking = true
        val forHub = opened
        val asked = Collections.unmodifiableList(addresses!!)
        Thread {
            val answers = HubProbe.ask(asked)
            runOnUiThread {
                if (forHub != opened || isDestroyed) {
                    return@runOnUiThread
                }
                checking = false
                val best = HubAddress.choose(answers, asked[0], node, if (reason == Reason.OPEN) null else hub)
                if (best != null) {
                    node = best.node
                    if (best.address != hub) {
                        val page = web?.url
                        showPage(best.address, HubAddress.moved(page, hub, best.address), null)
                        return@runOnUiThread
                    }
                }
                when (reason) {
                    // No address answers. The first one then shows the reason.
                    Reason.OPEN -> showPage(asked[0], asked[0] + HubAddress.START, null)
                    Reason.RELOAD -> web?.reload()
                    Reason.FAILED -> giveUp(why)
                    Reason.RESUME -> {}
                }
            }
        }.start()
    }

    private fun newWebView(): WebView {
        val view = WebView(this)
        // No white flash while a page loads.
        view.setBackgroundColor(color(R.color.background))
        val settings = view.settings
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.allowFileAccess = false
        settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        // A link with target="_blank" then loads in this view, so the link rules apply to it.
        settings.setSupportMultipleWindows(false)

        val origin = hub // shouldInterceptRequest runs on another thread
        view.webViewClient = object : WebViewClient() {
            // Android does not mark these parameters as non-null: each one can be null.
            override fun shouldInterceptRequest(v: WebView?, request: WebResourceRequest?): WebResourceResponse? {
                if (request == null) {
                    return null
                }
                if (HubAddress.blocksPage(request.url.toString(), origin, request.isForMainFrame)) {
                    return WebResourceResponse(
                        "text/plain", "utf-8", 403, "Blocked", null,
                        ByteArrayInputStream("This page is not on your hub.".toByteArray(StandardCharsets.UTF_8)),
                    )
                }
                return null
            }

            override fun onPageFinished(v: WebView?, url: String?) {
                if (v == null || url == null) {
                    return
                }
                // The script itself checks that the page is a terminal, and runs once on each page.
                val script = touchScroll()
                if (script != null && HubAddress.decide(url, origin) == HubAddress.Link.INSIDE) {
                    v.evaluateJavascript(script, null)
                }
                // One choice for all sessions on this device; the Reader is the default (owner, 2026-12-01).
                val path = Uri.parse(url).path
                if (v === web && reader == null && prefs().getBoolean("readerMode", true) &&
                    ReaderFeed.terminalOf(path) > 0
                ) {
                    showReader(false)
                }
                // The session list came, or the person went on to a session: back works as usual again.
                if (v === web && (HubAddress.START == path || ReaderFeed.terminalOf(path) > 0)) {
                    listAsked = false
                }
                if (v === web && HubAddress.START == path) {
                    watchWorkspace() // `dismissed` stays: back from a session comes here
                }
            }

            override fun onPageStarted(v: WebView?, url: String?, icon: Bitmap?) {
                if (v == null || url == null) {
                    return
                }
                // The Reader shows one terminal. Another page closes it.
                if (v === web && reader != null && ReaderFeed.terminalOf(Uri.parse(url).path) != readerTerminal) {
                    closeReader()
                }
                // Android asks neither check above about the target of a redirected POST form.
                if (HubAddress.blocksPage(url, origin, true)) {
                    v.stopLoading()
                    v.post {
                        if (v === web) {
                            prefs().edit().remove("openHub").apply()
                            showList("The hub sent the app to a page that is not on the hub.")
                        }
                    }
                }
            }

            override fun shouldOverrideUrlLoading(v: WebView?, request: WebResourceRequest?): Boolean {
                if (request == null) {
                    return true
                }
                val url = request.url.toString()
                return when (HubAddress.decide(url, hub)) {
                    HubAddress.Link.INSIDE -> false
                    HubAddress.Link.EXTERNAL -> {
                        if (request.isForMainFrame) {
                            openOutside(request.url)
                        }
                        true
                    }
                    HubAddress.Link.BLOCK -> true
                }
            }

            override fun onReceivedError(v: WebView?, request: WebResourceRequest?, error: WebResourceError?) {
                if (v != null && request != null && request.isForMainFrame) {
                    val description: CharSequence? = error?.description
                    val why = description.toString()
                    v.post {
                        if (v === web) {
                            if (addresses!!.size > 1) {
                                check(Reason.FAILED, why)
                            } else {
                                giveUp(why)
                            }
                        }
                    }
                }
            }

            override fun onRenderProcessGone(v: WebView?, detail: RenderProcessGoneDetail?): Boolean {
                v?.post {
                    if (v === web) {
                        showList("The page stopped. Open the hub again.")
                    }
                }
                return true
            }
        }

        // The default WebChromeClient shows alert, confirm and prompt. Only the file field needs code.
        view.webChromeClient = object : WebChromeClient() {
            override fun onShowFileChooser(
                v: WebView?,
                callback: ValueCallback<Array<Uri>>?,
                params: WebChromeClient.FileChooserParams?,
            ): Boolean {
                if (callback == null || params == null) {
                    return false
                }
                fileCallback?.onReceiveValue(null)
                fileCallback = callback
                val pick = params.createIntent()
                if (params.mode == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE) {
                    pick.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                }
                try {
                    startActivityForResult(pick, PICK_FILES)
                } catch (e: ActivityNotFoundException) {
                    fileCallback = null
                    return false
                }
                return true
            }
        }

        view.setDownloadListener { url, _, disposition, type, _ ->
            if (!url.startsWith("http") || HubAddress.decide(url, hub) != HubAddress.Link.INSIDE) {
                Toast.makeText(this, "This file cannot be saved.", Toast.LENGTH_SHORT).show()
                return@setDownloadListener
            }
            val file = URLUtil.guessFileName(url, disposition, type)
            try {
                val request = DownloadManager.Request(Uri.parse(url))
                    .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                    .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, file)
                getSystemService(DownloadManager::class.java).enqueue(request)
                Toast.makeText(this, "Saving $file to Downloads", Toast.LENGTH_SHORT).show()
            } catch (e: RuntimeException) {
                // A bad file name, no storage, or a disabled download service.
                Toast.makeText(this, "This file cannot be saved.", Toast.LENGTH_SHORT).show()
            }
        }
        return view
    }

    /** Terminal to Reader and back, in one tap. The choice is for all sessions on this device. */
    private fun toggleReader() {
        if (reader != null) {
            closeReader()
            prefs().edit().putBoolean("readerMode", false).apply()
            return
        }
        prefs().edit().putBoolean("readerMode", true).apply()
        dismissed = 0
        showReader(true)
        watchWorkspace()
    }

    private fun watchWorkspace() {
        workspaceWatch.removeCallbacks(lookAtWorkspace)
        workspaceWatch.postDelayed(lookAtWorkspace, 500)
    }

    /**
     * On the workspace, the Reader opens for the session that the person picks there, when the Reader is the
     * choice. The workspace writes its state some time after the page loads, and a pick loads no page.
     */
    private fun lookAtWorkspace() {
        val page = web
        val url: String? = page?.url
        if (page == null || isFinishing || HubAddress.START != Uri.parse(url.toString()).path) {
            return // another page: its load starts the watch again when it is the workspace
        }
        // No watch while a Reader is open or Terminal is the choice: closeReader and toggleReader start it again.
        if (reader != null || !prefs().getBoolean("readerMode", true)) {
            return
        }
        page.evaluateJavascript(SHOWN_TERMINAL) { value ->
            val terminal = parseTerminal(value)
            if (page === web && ReaderFeed.opensOnWorkspace(
                    prefs().getBoolean("readerMode", true), reader != null, terminal, dismissed,
                )
            ) {
                openReader(terminal)
            }
        }
        workspaceWatch.postDelayed(lookAtWorkspace, 1000)
    }

    /** The Reader for the terminal on the page. `asked`: the person tapped, so say when there is none. */
    private fun showReader(asked: Boolean) {
        val page = web ?: return
        page.evaluateJavascript(SHOWN_TERMINAL) { value ->
            val terminal = parseTerminal(value)
            if (page !== web || reader != null) {
                return@evaluateJavascript
            }
            if (terminal <= 0) {
                if (asked) {
                    Toast.makeText(this, "Open a terminal first.", Toast.LENGTH_SHORT).show()
                }
                return@evaluateJavascript
            }
            openReader(terminal)
        }
    }

    /** The web view stays under the Reader, so its terminal keeps its connection. */
    private fun openReader(terminal: Long) {
        closeReader()
        val screen = ReaderScreen(
            this, hub!!, terminal, drafts, pendingSends,
            addresses!![0] + "#" + terminal, this::sent,
        )
        reader = screen
        readerTerminal = terminal
        web!!.visibility = View.GONE
        root.addView(screen, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        if (resumed) {
            screen.start() // else onResume starts it
        }
        mode!!.text = "Terminal"
    }

    private fun closeReader() {
        val screen = reader ?: return
        screen.stop()
        drafts[addresses!![0] + "#" + readerTerminal] = screen.draft()
        root.removeView(screen)
        reader = null
        readerTerminal = 0
        web?.visibility = View.VISIBLE
        mode?.text = "Reader"
        if (web != null) {
            watchWorkspace() // it stops at once on a page that is not the workspace
        }
    }

    /** A text went. A Reader that opened again while it went must not keep it in its input box. */
    private fun sent(key: String, text: String, problem: String?) {
        pendingSends.remove(key)
        if (problem == null && text == drafts[key]) {
            drafts.remove(key)
        }
        val screen = reader
        if (screen != null && key == screen.draftKey()) {
            screen.finished(text, problem)
        }
    }

    /** The swipe on the terminal scrolls its history. Null when the build has no script. */
    private fun touchScroll(): String? {
        val script = touchScroll ?: try {
            assets.open("touch-scroll.js").use { String(readAll(it), StandardCharsets.UTF_8) }
        } catch (e: IOException) {
            ""
        }
        touchScroll = script
        return if (script.isEmpty()) null else script
    }

    private fun openOutside(url: Uri) {
        try {
            startActivity(Intent(Intent.ACTION_VIEW, url).addCategory(Intent.CATEGORY_BROWSABLE))
        } catch (e: ActivityNotFoundException) {
            Toast.makeText(this, "No app can open this link.", Toast.LENGTH_SHORT).show()
        }
    }

    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        super.onActivityResult(code, result, data)
        val callback = fileCallback
        if (code != PICK_FILES || callback == null) {
            return
        }
        var files: Array<Uri>? = null
        if (result == RESULT_OK && data != null) {
            val many = data.clipData
            val one = data.data
            if (many != null) {
                files = Array(many.itemCount) { i -> many.getItemAt(i).uri }
            } else if (one != null) {
                files = arrayOf(one)
            }
        }
        callback.onReceiveValue(files)
        fileCallback = null
    }

    /** The system back gesture and button, and the edge swipe. False when no hub is open. */
    private fun back(): Boolean {
        if (addresses == null) {
            return false
        }
        // One swipe also closes the keyboard; the system's own back would take two.
        val keyboard: InputMethodManager? = getSystemService(InputMethodManager::class.java)
        keyboard?.hideSoftInputFromWindow(root.windowToken, 0)
        val url: String? = web?.url
        val path = if (url == null) null else Uri.parse(url).path
        val onHub = url != null && HubAddress.decide(url, hub) == HubAddress.Link.INSIDE
        when (EdgeSwipe.step(onHub, HubAddress.START == path, reader != null, listAsked)) {
            EdgeSwipe.Step.CLOSE_READER -> {
                dismissed = readerTerminal // the workspace watch must not open it again at once
                closeReader()
            }
            EdgeSwipe.Step.SESSION_LIST -> {
                val from = if (reader != null) readerTerminal else ReaderFeed.terminalOf(path)
                closeReader()
                dismissed = from
                listAsked = true
                web!!.loadUrl(hub + HubAddress.START)
            }
            EdgeSwipe.Step.HUB_LIST -> {
                closeReader()
                prefs().edit().remove("openHub").apply()
                showList("")
            }
        }
        return true
    }

    /**
     * With gesture navigation the system owns the screen edge. Android lets the app take back at most 200 dp of
     * each edge's height: this strip, in the middle of the hub page, where a thumb swipes. There the app's
     * EdgeSwipe goes back, in one swipe also with the keyboard open.
     */
    private fun excludeEdge() {
        val density = resources.displayMetrics.density
        val top = root.paddingTop
        val height = root.height - top - root.paddingBottom
        val strip = EdgeSwipe.strip(height / density)
        root.systemGestureExclusionRects = if (web == null) {
            emptyList()
        } else {
            listOf(
                Rect(
                    root.paddingLeft, top + Math.round(strip[0] * density),
                    root.paddingLeft + Math.round(EdgeSwipe.EDGE * density), top + Math.round(strip[1] * density),
                ),
            )
        }
    }

    @Suppress("OVERRIDE_DEPRECATION", "DEPRECATION") // The target SDK is 35, which still calls this.
    override fun onBackPressed() {
        if (!back()) {
            super.onBackPressed()
        }
    }

    /**
     * A swipe from the left screen edge goes back, also on the terminal. It is for three-button navigation: with
     * gesture navigation the system takes the edge first and calls onBackPressed. Other touches go to the page.
     */
    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        val density = resources.displayMetrics.density
        // Window coordinates: in split screen the app's left edge is not the screen's.
        val x = event.x / density
        val y = event.y / density
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN ->
                if (web != null) {
                    edgeSwipe.down(x, y)
                } else {
                    edgeSwipe.cancel() // on the hub list a swipe must not close the app
                }
            MotionEvent.ACTION_MOVE -> {
                if (edgeSwipe.taken()) {
                    return true
                }
                if (edgeSwipe.move(x, y)) {
                    // The page saw the touch start. It must see an end too.
                    val cancel = MotionEvent.obtain(event)
                    cancel.action = MotionEvent.ACTION_CANCEL
                    super.dispatchTouchEvent(cancel)
                    cancel.recycle()
                    return true
                }
            }
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_POINTER_UP -> {
                if (edgeSwipe.taken()) {
                    edgeSwipe.otherFinger()
                    return true
                }
                edgeSwipe.otherFinger()
            }
            MotionEvent.ACTION_UP -> {
                if (edgeSwipe.taken()) {
                    if (edgeSwipe.up(x, y)) {
                        back()
                    }
                    return true
                }
                edgeSwipe.cancel()
            }
            MotionEvent.ACTION_CANCEL -> {
                val taken = edgeSwipe.taken()
                edgeSwipe.cancel()
                if (taken) {
                    return true // the page got its cancel already
                }
            }
            else ->
                if (edgeSwipe.taken()) {
                    return true
                }
        }
        return super.dispatchTouchEvent(event)
    }

    override fun onPause() {
        super.onPause()
        resumed = false
        reader?.stop()
        workspaceWatch.removeCallbacks(lookAtWorkspace)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        reader?.start()
        if (web != null) {
            watchWorkspace() // it stops at once on a page that is not the workspace
        }
        // The network can change while the app is not on the screen.
        val all = addresses
        if (web != null && all != null && all.size > 1) {
            check(Reason.RESUME, null)
        }
    }

    override fun onSaveInstanceState(out: Bundle) {
        super.onSaveInstanceState(out)
        val screen = reader
        if (screen != null) {
            drafts[addresses!![0] + "#" + readerTerminal] = screen.draft()
        }
        val keys = ArrayList<String>()
        val texts = ArrayList<String>()
        var size = 0
        for ((key, text) in drafts) {
            if (text.isEmpty() || size + text.length > SAVED_DRAFT_CHARS) {
                continue // shortcut: a draft past the limit is not saved; it stays while the activity lives
            }
            size += text.length
            keys.add(key)
            texts.add(text)
        }
        out.putStringArray("draftKeys", keys.toTypedArray())
        out.putStringArray("draftTexts", texts.toTypedArray())
        val page = web
        if (page != null) {
            out.putString("address", hub)
            out.putString("node", node)
            page.saveState(out)
        }
    }

    override fun onDestroy() {
        dropWeb()
        super.onDestroy()
    }

    private fun dp(value: Int): Int {
        return Math.round(value * resources.displayMetrics.density)
    }

    private fun text(value: String, size: Int): TextView {
        val view = TextView(this)
        view.text = value
        view.setTextSize(size.toFloat())
        view.setPadding(0, dp(6), 0, dp(6))
        return view
    }

    private fun color(id: Int): Int {
        return resources.getColor(id, theme)
    }

    private fun muted(view: TextView): TextView {
        view.setTextColor(color(R.color.muted))
        return view
    }

    private fun button(label: String): Button {
        val view = Button(this)
        view.text = label
        view.setAllCaps(false)
        return view
    }

    private companion object {
        const val PICK_FILES = 1

        /** Saved drafts stay small: Android drops the saved state of an activity that passes about 1 MB. */
        const val SAVED_DRAFT_CHARS = 64 * 1024

        /**
         * The terminal on the page: /terminals/N, or the focused pane of the workspace.
         * shortcut: reads the workspace's own saved state (workspace.js, key llmb.workspace.v1); ask the hub for a
         * page API if that key changes.
         */
        const val SHOWN_TERMINAL = "(function () {" +
            "var m = /^\\/terminals\\/(\\d+)$/.exec(location.pathname); if (m) return +m[1];" +
            "if (location.pathname !== '" + HubAddress.START + "') return 0;" +
            "try { var s = JSON.parse(localStorage.getItem('llmb.workspace.v1') || '{}'), id = s.slots && s.slots[s.focus | 0];" +
            " if (/^\\d+$/.test(String(id))) return +id; } catch (e) {} return 0; })()"

        fun parseTerminal(value: String?): Long {
            return try {
                (value ?: "").replace("\"", "").toLong()
            } catch (e: NumberFormatException) {
                0
            }
        }

        fun readAll(input: InputStream): ByteArray {
            val bytes = ByteArrayOutputStream()
            val part = ByteArray(4096)
            var n = input.read(part)
            while (n >= 0) {
                bytes.write(part, 0, n)
                n = input.read(part)
            }
            return bytes.toByteArray()
        }
    }
}
