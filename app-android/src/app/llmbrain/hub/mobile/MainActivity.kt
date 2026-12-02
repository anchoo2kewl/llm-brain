package app.llmbrain.hub.mobile

import android.app.Activity
import android.app.AlertDialog
import android.app.DownloadManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.SharedPreferences
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Rect
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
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
import android.widget.EditText
import android.widget.FrameLayout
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

/**
 * The hub list, or one hub: its session list (native) and one session, in the Reader (native) or in the hub's
 * terminal page. A window of 600 dp or more shows the list and the session side by side.
 */
class MainActivity : Activity(), SessionsPane.Listener, SessionBar.Listener {
    private lateinit var root: LinearLayout
    private var web: WebView? = null
    private var hub: String? = null               // the address in use; the link rules apply to it
    private var addresses: List<String>? = null   // every address of the open hub
    private var node: String? = null              // the node name the hub answered with
    private var opened = 0                        // changes with each hub, so a late check is dropped
    private var checking = false
    private var fileCallback: ValueCallback<Array<Uri>>? = null
    private val edgeSwipe = EdgeSwipe()
    private var touchScroll: String? = null       // the terminal's touch scroll script, from the APK
    private var reader: ReaderScreen? = null      // the Reader over the terminal page, or null
    private var readerTerminal = 0L
    private val drafts = HashMap<String, String>() // unsent Reader text per hub and terminal
    private var resumed = false  // the Reader and the list ask the hub only while the app is in front
    private val pendingSends = HashSet<String>() // Reader sends under way, by draft key

    // The screen of an open hub. Made once for each hub: a fold or unfold only changes sizes, never reloads.
    private var sessionsPane: SessionsPane? = null
    private var divider: View? = null
    private var sessionSide: LinearLayout? = null
    private var bar: SessionBar? = null
    private var content: FrameLayout? = null
    private var empty: TextView? = null
    private var sessions: List<Session> = emptyList()
    private var current = 0L      // the open terminal, or 0
    private var pagesOpen = false // the hub's own pages are open instead of a session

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
            (page.parent as? ViewGroup)?.removeView(page)
            page.destroy()
            web = null
        }
    }

    /** Leave the open hub's screen: its list stops asking, and its page goes. */
    private fun dropHubScreen() {
        dropWeb()
        sessionsPane?.stop()
        sessionsPane = null
        divider = null
        sessionSide = null
        bar = null
        content = null
        empty = null
        sessions = emptyList()
        current = 0
        pagesOpen = false
        root.removeAllViews()
    }

    private fun showList(problem: String) {
        dropHubScreen()
        hub = null
        addresses = null
        opened++
        val list = LinearLayout(this)
        list.orientation = LinearLayout.VERTICAL
        val pad = dp(16)
        list.setPadding(pad, dp(8), pad, pad)

        list.addView(Look.text(this, "Brain Hub", 26f, R.color.text, true))
        val note = Look.text(
            this,
            "Connect Tailscale first. The app opens only tailnet and loopback addresses. " +
                "For one hub with several addresses, put a space between them. " +
                "The app uses another one if one fails.",
            14f, R.color.muted, false,
        )
        note.setPadding(0, dp(12), 0, dp(8))
        note.setLineSpacing(0f, 1.2f)
        list.addView(note)
        val address = EditText(this)
        address.hint = "http://your-mac.your-tailnet.ts.net:8787"
        address.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI or
            InputType.TYPE_TEXT_FLAG_MULTI_LINE
        address.maxLines = 4
        address.setHorizontallyScrolling(false)
        address.typeface = Look.font(this, false)
        address.textSize = 15f
        list.addView(address)
        val error = Look.text(this, problem, 14f, R.color.bad, false)
        val open = Look.word(this, "Open hub")
        open.gravity = Gravity.CENTER_VERTICAL or Gravity.START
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
            val saved = Look.text(this, "Saved hubs (hold one to remove it)", 14f, R.color.muted, true)
            saved.setPadding(dp(4), dp(20), 0, dp(8))
            list.addView(saved)
        }
        for (saved in hubs) {
            val first = saved[0]
            val entry = Look.text(
                this, if (saved.size > 1) first + " (+" + (saved.size - 1) + " more)" else first, 15f, R.color.text, false,
            )
            entry.gravity = Gravity.CENTER_VERTICAL
            entry.minHeight = dp(56)
            entry.setPadding(dp(16), dp(8), dp(16), dp(8))
            entry.background = Look.pressable(this, color(R.color.card))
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
            val spaced = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            spaced.bottomMargin = dp(8)
            list.addView(entry, spaced)
        }
        val scroll = ScrollView(this)
        scroll.addView(list)
        root.addView(
            scroll,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
    }

    /** `first` names a saved hub. `state`: the saved state of the activity, to restore its session. */
    private fun openHub(first: String, state: Bundle?) {
        val found = savedHubs().firstOrNull { it[0] == first }
        if (found == null) {
            showList("")
            return
        }
        dropHubScreen()
        addresses = found
        node = null
        checking = false
        opened++
        prefs().edit().putString("openHub", first).apply()
        current = state?.getLong("terminal") ?: 0
        pagesOpen = state?.getBoolean("pages") ?: false

        val panes = LinearLayout(this)
        val list = SessionsPane(this, { hub }, this)
        sessionsPane = list
        val line = View(this)
        line.setBackgroundColor(color(R.color.card))
        divider = line
        val side = LinearLayout(this)
        side.orientation = LinearLayout.VERTICAL
        sessionSide = side
        val top = SessionBar(this, this)
        bar = top
        val frame = FrameLayout(this)
        frame.setBackgroundColor(color(R.color.terminal))
        content = frame
        val hint = Look.text(this, "Pick a session.", 16f, R.color.muted, false)
        hint.gravity = Gravity.CENTER
        empty = hint
        frame.addView(hint, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        side.addView(top)
        side.addView(frame, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        panes.addView(list)
        panes.addView(line)
        panes.addView(side)
        root.addView(panes, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        updateScreen()
        if (resumed) {
            list.start() // else onResume starts it
        }

        // A restored page keeps the address it had.
        val restored = state?.getString("address")
        if (restored != null && found.contains(restored)) {
            node = state.getString("node")
            showPage(restored, pageFor(restored), state)
        } else if (found.size > 1) {
            check(Reason.OPEN, null)
        } else {
            showPage(first, pageFor(first), null)
        }
    }

    /** The page of the open session on `address`, or null when none is open. */
    private fun pageFor(address: String): String? {
        return when {
            current > 0 -> "$address/terminals/$current?view=term"
            pagesOpen -> address + HubAddress.START
            else -> null
        }
    }

    /** Use one address of the open hub, in a new web view. `url`: the page to load, or null for none yet. */
    private fun showPage(address: String, url: String?, state: Bundle?) {
        dropWeb()
        hub = address
        val page = newWebView()
        web = page
        content?.addView(page, 0, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        if ((state == null || page.restoreState(state) == null) && url != null) {
            page.loadUrl(url)
        }
        sessionsPane?.refresh() // the list waited for an address
        applyMode()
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
                        val next = if (page != null && page.startsWith("http")) {
                            HubAddress.moved(page, hub, best.address)
                        } else {
                            pageFor(best.address)
                        }
                        showPage(best.address, next, null)
                        return@runOnUiThread
                    }
                }
                when (reason) {
                    // No address answers. The first one then shows the reason.
                    Reason.OPEN -> showPage(asked[0], pageFor(asked[0]), null)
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
                if (v == null || url == null || HubAddress.decide(url, origin) != HubAddress.Link.INSIDE) {
                    return
                }
                // Each script checks that the page is a terminal, and runs once on each page.
                v.evaluateJavascript(HubPage.CHROME, null)
                val script = touchScroll()
                if (script != null) {
                    v.evaluateJavascript(script, null)
                }
            }

            override fun onPageStarted(v: WebView?, url: String?, icon: Bitmap?) {
                if (v == null || url == null) {
                    return
                }
                // Back, forward and redirects do not ask shouldOverrideUrlLoading: the same view=term rule.
                val term = if (HubAddress.decide(url, origin) == HubAddress.Link.INSIDE) ReaderFeed.termViewUrl(url) else null
                if (term != null) {
                    v.stopLoading()
                    v.loadUrl(term)
                    return
                }
                // A link on a hub page can open another terminal, or leave the terminal: the bar follows.
                if (v === web && sessionOpen() && url.startsWith("http") && HubAddress.decide(url, origin) == HubAddress.Link.INSIDE) {
                    val id = ReaderFeed.terminalOf(Uri.parse(url).path)
                    if (id != current) {
                        current = id
                        pagesOpen = id == 0L
                        applyMode()
                    }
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
                    HubAddress.Link.INSIDE -> {
                        // A terminal link from a hub page opens the CLI view, whatever the hub_view cookie says.
                        val term = if (request.isForMainFrame) ReaderFeed.termViewUrl(url) else null
                        if (term != null) {
                            v?.loadUrl(term)
                        }
                        term != null
                    }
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

    private fun sessionOpen(): Boolean {
        return current > 0 || pagesOpen
    }

    private fun readerMode(): Boolean {
        // One choice for all sessions on this device; the Reader is the default (owner, 2026-12-01).
        return prefs().getBoolean("readerMode", true)
    }

    /** Whether a terminal on the hub's list is a shell; null when it is not on the list. */
    private fun shellOf(id: Long): Boolean? {
        return sessions.firstOrNull { it.id == id }?.let { SessionBoard.isShell(it) }
    }

    /** Show or hide each part for the window's width and the open session. A fold or unfold comes here too. */
    private fun updateScreen() {
        val list = sessionsPane ?: return
        val wide = SessionBoard.wide(resources.configuration.screenWidthDp)
        val open = sessionOpen()
        list.visibility = if (wide || !open) View.VISIBLE else View.GONE
        list.layoutParams = if (wide) {
            LinearLayout.LayoutParams(dp(SessionBoard.LIST_DP), ViewGroup.LayoutParams.MATCH_PARENT)
        } else {
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f)
        }
        divider?.visibility = if (wide) View.VISIBLE else View.GONE
        divider?.layoutParams = LinearLayout.LayoutParams(dp(1), ViewGroup.LayoutParams.MATCH_PARENT)
        sessionSide?.visibility = if (wide || open) View.VISIBLE else View.GONE
        sessionSide?.layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f)
        bar?.visibility = if (open) View.VISIBLE else View.GONE
        empty?.visibility = if (open) View.GONE else View.VISIBLE
        web?.visibility = if (open && reader == null) View.VISIBLE else View.GONE
        list.selected = current
        val session = sessions.firstOrNull { it.id == current }
        // No Reader for the hub pages or a shell.
        val showsReader: Boolean? = if (current == 0L || pagesOpen || (session != null && SessionBoard.isShell(session))) null else reader != null
        bar?.show(if (current > 0) session else null, current, showsReader, !wide)
    }

    override fun onConfigurationChanged(config: Configuration) {
        super.onConfigurationChanged(config)
        updateScreen()
    }

    /** Open the Reader or the terminal, as the choice and the session's provider say. */
    private fun applyMode() {
        val list = sessionsPane
        val want = current > 0 && !pagesOpen && list != null &&
            SessionBoard.showsReader(readerMode(), list.loaded(), shellOf(current))
        if (want && (reader == null || readerTerminal != current)) {
            openReader(current)
        } else if (!want && reader != null && (readerTerminal != current || pagesOpen || shellOf(current) == true ||
                !readerMode())
        ) {
            closeReader()
        }
        updateScreen()
    }

    override fun open(session: Session) {
        openTerminal(session.id)
    }

    private fun openTerminal(id: Long) {
        if (id == current && !pagesOpen) {
            updateScreen()
            return
        }
        closeReader()
        current = id
        pagesOpen = false
        val address = hub
        // Always the terminal view. The hub would else open the view used last, which can be the chat.
        if (address != null) {
            web?.loadUrl("$address/terminals/$id?view=term")
        }
        applyMode()
    }

    /** Back to the list. The page goes, so the terminal's connection closes. */
    private fun closeSession() {
        closeReader()
        current = 0
        pagesOpen = false
        web?.loadUrl("about:blank")
        updateScreen()
    }

    override fun listChanged(sessions: List<Session>) {
        this.sessions = sessions
        bar?.sessions(sessions)
        applyMode()
    }

    override fun listFailed() {
        // The check moves to another address only when the one in use does not answer.
        if (addresses!!.size > 1) {
            check(Reason.RESUME, null)
        }
    }

    override fun showHubs() {
        prefs().edit().remove("openHub").apply()
        showList("")
    }

    override fun backToList() {
        closeSession()
    }

    /** Terminal to Reader and back, in one tap. The choice is for all sessions on this device. */
    override fun toggleMode() {
        if (reader != null) {
            prefs().edit().putBoolean("readerMode", false).apply()
            closeReader()
        } else {
            prefs().edit().putBoolean("readerMode", true).apply()
            openReader(current)
        }
        updateScreen()
    }

    override fun reload() {
        if (addresses!!.size > 1) {
            check(Reason.RELOAD, null)
        } else {
            web?.reload()
        }
    }

    override fun hubPages() {
        closeReader()
        current = 0
        pagesOpen = true
        val address = hub
        if (address != null) {
            web?.loadUrl(address + HubAddress.START)
        }
        updateScreen()
    }

    /** The web view stays under the Reader. */
    private fun openReader(terminal: Long) {
        val address = hub
        val frame = content
        if (address == null || frame == null || terminal <= 0) {
            return // no address yet: showPage calls applyMode again
        }
        closeReader()
        val screen = ReaderScreen(
            this, address, terminal, drafts, pendingSends,
            addresses!![0] + "#" + terminal, this::sent,
        )
        reader = screen
        readerTerminal = terminal
        frame.addView(screen, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        if (resumed) {
            screen.start() // else onResume starts it
        }
        updateScreen()
    }

    private fun closeReader() {
        val screen = reader ?: return
        screen.stop()
        drafts[addresses!![0] + "#" + readerTerminal] = screen.draft()
        (screen.parent as? ViewGroup)?.removeView(screen)
        reader = null
        readerTerminal = 0
        updateScreen()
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
        when (EdgeSwipe.step(true, sessionOpen())) {
            EdgeSwipe.Step.SESSION_LIST -> closeSession()
            EdgeSwipe.Step.HUB_LIST -> showHubs()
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
        root.systemGestureExclusionRects = if (addresses == null) {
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
                if (addresses != null) {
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
        sessionsPane?.stop()
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        reader?.start()
        sessionsPane?.start()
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
        out.putLong("terminal", current)
        out.putBoolean("pages", pagesOpen)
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

    private fun color(id: Int): Int {
        return resources.getColor(id, theme)
    }

    private companion object {
        const val PICK_FILES = 1

        /** Saved drafts stay small: Android drops the saved state of an activity that passes about 1 MB. */
        const val SAVED_DRAFT_CHARS = 64 * 1024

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
