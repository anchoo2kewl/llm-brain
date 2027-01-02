package app.llmbrain.hub.mobile

import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.SharedPreferences
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Rect
import android.net.Uri
import java.util.UUID
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.text.InputType
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.webkit.RenderProcessGoneDetail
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
 * The hub list, or one hub: its session list and one session, in the Reader or the terminal (all native). A web view
 * shows only the hub's own pages (settings, files). A window of 600 dp or more shows the list and the session side
 * by side.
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
    private var reader: ReaderScreen? = null      // the open session's Reader, or null
    private var terminal: TerminalScreen? = null  // the open session's terminal, or null
    private var started = false  // the terminal is connected only while the activity is visible
    private var textPage: WebView? = null         // the hub's Text page of the open session, in place of the Reader
    private var phoneView: String? = null         // the hub's setting; null while the hub has no Text pages
    private var textFailed = false
    private var readerTerminal = 0L
    private val drafts = HashMap<String, String>() // unsent Reader text per hub and terminal
    private val outboxes = HashMap<String, Outbox.Box>() // sent Reader text the transcript does not show yet, same keys
    private var resumed = false  // the Reader and the list ask the hub only while the app is in front
    private val pendingSends = HashSet<String>() // Reader sends under way, by draft key

    // The screen of an open hub. Made once for each hub: a fold or unfold only changes sizes, never reloads.
    private var sessionsPane: SessionsPane? = null
    private var divider: View? = null
    private var sessionSide: LinearLayout? = null
    private var bar: SessionBar? = null
    private var answers: AnswerPanel? = null // the agent's question with its answer buttons
    private var content: FrameLayout? = null
    private var empty: TextView? = null
    private var sessions: List<Session> = emptyList()
    private var current = 0L      // the open terminal, or 0
    private var pagesOpen = false // the hub's own pages are open instead of a session

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        val installation = prefs().getString("hubInstallation", null) ?: UUID.randomUUID().toString().replace("-", "").also {
            prefs().edit().putString("hubInstallation", it).apply()
        }
        val info = packageManager.getPackageInfo(packageName, 0)
        fun field(value: String) = value.filter { it in ' '..'~' && it != ';' && it != '=' }.take(64)
        val build = runCatching { assets.open("client-build.txt").bufferedReader().use { it.readLine() } }.getOrNull().orEmpty()
        HubCall.client = "kind=android; id=${field(installation)}; version=${field(info.versionName.orEmpty())}; build=${field(build)}; os=Android ${field(Build.VERSION.RELEASE)}; machine=${field(Build.MODEL)}"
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
                val keyboard = (view.rootWindowInsets ?: insets).isVisible(WindowInsets.Type.ime())
                terminal?.keyboardVisible(keyboard)
                reader?.keyboardVisible(keyboard)
                val safe = insets.getInsets(
                    WindowInsets.Type.systemBars() or WindowInsets.Type.ime() or WindowInsets.Type.displayCutout(),
                )
                view.setPadding(safe.left, safe.top, safe.right, safe.bottom)
                return@setOnApplyWindowInsetsListener WindowInsets.CONSUMED
            }
            val original = view.rootWindowInsets ?: insets
            val keyboard = original.systemWindowInsetBottom > original.stableInsetBottom
            terminal?.keyboardVisible(keyboard)
            reader?.keyboardVisible(keyboard)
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

    /** The page that asked for files goes. */
    private fun dropFiles() {
        fileCallback?.onReceiveValue(null)
        fileCallback = null
    }

    private fun dropWeb() {
        closeReader()
        dropFiles()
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
        closeTerminal()
        sessionsPane?.stop()
        sessionsPane = null
        divider = null
        sessionSide = null
        bar = null
        answers = null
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
        phoneView = null
        textFailed = false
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
        phoneView = prefs().getString("phoneView#$first", null) // of the last time, so that no other view shows first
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
        val ask = AnswerPanel(this, { hub }, this::typeAnswer)
        answers = ask
        side.addView(top)
        side.addView(ask)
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

    /** The hub page on `address` when the hub's pages are open, else null: a session is native. */
    private fun pageFor(address: String): String? {
        return if (pagesOpen) address + HubAddress.START else null
    }

    /**
     * Use one address of the open hub. `url`: the hub page to load in a new web view, or null for none. An open
     * terminal attaches again on the new address.
     */
    private fun showPage(address: String, url: String?, state: Bundle?) {
        dropWeb()
        val moved = hub != null && hub != address
        hub = address
        if (pagesOpen && url != null) {
            val page = newWebView()
            web = page
            content?.addView(page, 0, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            if (state == null || page.restoreState(state) == null) {
                page.loadUrl(url)
            }
        }
        if (moved) {
            terminal?.reload()
            textFailed = false
            if (textShows()) openReader(readerTerminal)
        }
        askPhoneView(address)
        sessionsPane?.refresh() // the list waited for an address
        applyMode()
    }

    /** The hub's setting, and with it whether the hub has Text pages. A failure keeps what the app knows. */
    private fun askPhoneView(address: String, resumeReader: Boolean = false) {
        val forHub = opened
        Thread {
            val reply = try {
                HubCall.call(address, "GET", "/api/prefs", null, anyStatus = true)
            } catch (e: IOException) {
                return@Thread
            }
            if (reply.code != 200 && reply.code != 404) {
                return@Thread
            }
            val found = SessionBoard.phoneView(reply.body)
            runOnUiThread {
                if (forHub != opened || address != hub || isDestroyed) return@runOnUiThread
                val previous = phoneView
                val retry = resumeReader && resumed && found != null && (textFailed || reader != null)
                if (retry) textFailed = false
                if (previous != found) {
                    phoneView = found
                    prefs().edit().putString("phoneView#" + addresses!![0], found).apply()
                }
                if ((previous == found && !retry) || readerHasUnsent()) return@runOnUiThread
                val swap = reader != null && SessionBoard.useTextPage(found, textFailed) || textPage != null && found == null
                if (swap) {
                    closeReader()
                }
                applyMode()
            }
        }.start()
    }

    private enum class Reason { OPEN, RELOAD, RESUME, FAILED }

    private var reloadAfterCheck = false

    private fun giveUp(why: String?) {
        prefs().edit().remove("openHub").apply()
        showList("Cannot reach the hub: $why. Check that Tailscale is connected.")
    }

    /** Ask each address, then move to another one only if the address in use does not answer. */
    private fun check(reason: Reason, why: String?) {
        if (checking) {
            // The check that runs can still move the page. A failed page must not stay silent.
            if (reason == Reason.RELOAD) {
                reloadAfterCheck = true // a Reload must always attach again, also during a check on resume
            }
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
                if (reloadAfterCheck) {
                    reloadAfterCheck = false
                    check(Reason.RELOAD, null) // the Reload tapped during this check
                    return@runOnUiThread
                }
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
                    // A Reload during the first check: no page yet, so the first address shows the reason.
                    Reason.RELOAD -> if (hub == null) {
                        showPage(asked[0], pageFor(asked[0]), null)
                    } else {
                        web?.reload()
                        reloadText()
                        terminal?.reload()
                    }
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

            override fun onPageStarted(v: WebView?, url: String?, icon: Bitmap?) {
                if (v == null || url == null) {
                    return
                }
                // Back, forward and redirects do not ask shouldOverrideUrlLoading: a terminal page opens natively.
                val id = terminalPage(url, origin)
                if (id > 0) {
                    v.stopLoading()
                    v.post { if (v === web || v === textPage) openTerminal(id) }
                    return
                }
                // Android asks neither check above about the target of a redirected POST form.
                if (HubAddress.blocksPage(url, origin, true)) {
                    v.stopLoading()
                    v.post {
                        if (v === web || v === textPage) {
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
                        // A terminal link on a hub page opens the native terminal.
                        val id = if (request.isForMainFrame) terminalPage(url, hub) else 0L
                        if (id > 0) {
                            // Not inside the web view's own callback: opening the terminal destroys the web view.
                            v?.post { if (v === web || v === textPage) openTerminal(id) }
                        }
                        // Another hub page opens as one: the session's Text page has no way back from it.
                        val leaves = id == 0L && v != null && v === textPage && request.isForMainFrame && !isTextPage(request.url)
                        if (leaves) {
                            v?.post { if (v === textPage) hubPages(request.url.encodedPath + (request.url.encodedQuery?.let { "?$it" } ?: "")) }
                        }
                        id > 0 || leaves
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
                        if (v === textPage) { // Keep the Reader until Reload, a new address or a successful resume.
                            closeReader()
                            textFailed = true
                            applyMode()
                            if (addresses!!.size > 1) check(Reason.RESUME, why)
                        } else if (v === web) {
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
                    if (v === web || v === textPage) {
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

        view.setDownloadListener { url, _, disposition, type, _ -> HubDownload.save(this, url, disposition, type, hub) }
        return view
    }

    private fun sessionOpen(): Boolean {
        return current > 0 || pagesOpen
    }

    private var console = false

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
        web?.visibility = if (pagesOpen) View.VISIBLE else View.GONE
        list.selected = current
        val session = sessions.firstOrNull { it.id == current }
        // No Reader for the hub pages or a shell.
        val showsReader: Boolean? = if (current == 0L || pagesOpen || (session != null && SessionBoard.isShell(session))) null else textShows()
        bar?.meterOffered = terminal != null
        bar?.linksOffered = textPage == null
        bar?.textOffered = phoneView != null
        bar?.show(if (current > 0) session else null, current, showsReader, !wide)
        answers?.show(if (open && !pagesOpen && textPage == null) session else null) // the Text page has its own buttons
    }

    override fun onConfigurationChanged(config: Configuration) {
        super.onConfigurationChanged(config)
        updateScreen()
    }

    /** The conversation as text is on the screen: the hub's Text page, or the Reader. */
    private fun textShows(): Boolean = reader != null || textPage != null

    /** Open the Reader or the terminal, as the choice and the session's provider say. */
    private fun applyMode() {
        val list = sessionsPane
        val want = current > 0 && !pagesOpen && list != null &&
            SessionBoard.showsReader(!console, list.loaded(), shellOf(current))
        if (want && (!textShows() || readerTerminal != current)) {
            openReader(current)
        } else if (!want && textShows() && (readerTerminal != current || pagesOpen || shellOf(current) == true ||
                console && !readerHasUnsent())
        ) {
            closeReader()
        }
        // The terminal shows when the Reader does not. One at a time: a Reader closes the terminal's connection.
        val id = if (!textShows() && !pagesOpen) current else 0L
        if (terminal?.terminal != id) {
            closeTerminal()
            val frame = content
            val address = hub
            if (id > 0 && frame != null && address != null) {
                val screen = TerminalScreen(this, { hub }, id, shellOf(id) == true, drafts[terminalDraftKey(id)] ?: "")
                terminal = screen
                root.requestApplyInsets()
                frame.addView(screen, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                if (started) {
                    screen.start() // else onStart starts it
                }
            }
        }
        // The list can load after the terminal opened: a shell then gets the shell's input bar.
        if (shellOf(id) == true) {
            terminal?.shell = true
        }
        updateScreen()
    }

    /** An answer wants typed text: the input box of the terminal or the Reader takes it. */
    private fun typeAnswer() {
        terminal?.typeAnswer() ?: reader?.typeAnswer()
    }

    /** Unsent input bar text per hub and terminal, next to the Reader's drafts. */
    private fun terminalDraftKey(id: Long): String {
        return addresses?.get(0) + "#t" + id
    }

    private fun closeTerminal() {
        val screen = terminal ?: return
        screen.stop() // first: it sends a pending Enter and clears the sent text, so the draft does not keep it
        if (addresses != null) {
            drafts[terminalDraftKey(screen.terminal)] = screen.draft()
        }
        (screen.parent as? ViewGroup)?.removeView(screen)
        terminal = null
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
        dropWeb()
        console = false
        current = id
        pagesOpen = false
        applyMode()
    }

    /** Back to the list. The terminal's connection closes, and a hub page goes. */
    private fun closeSession() {
        closeReader()
        closeTerminal()
        dropWeb()
        current = 0
        pagesOpen = false
        updateScreen()
    }

    override fun listChanged(sessions: List<Session>) {
        this.sessions = sessions
        bar?.sessions(sessions)
        answers?.sessions(sessions)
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

    override fun sessionLinks() {
        val id = current
        val origin = hub
        val links = TerminalRules.recentLinks(reader?.linkText().orEmpty() + "\n" + terminal?.linkText().orEmpty())
        val dialog = AlertDialog.Builder(this).setTitle("Session links").setNegativeButton("Done", null)
        if (links.isEmpty()) {
            dialog.setMessage("No web links found. For AWS, use a device link. A desktop localhost callback cannot finish on this device.")
        } else {
            dialog.setItems(links.map { Uri.parse(it).host + "\n" + it }.toTypedArray()) { _, index ->
                if (id == current && origin == hub) openOutside(Uri.parse(links[index]))
            }
        }
        dialog.show()
    }

    override fun toggleMode() {
        console = textShows()
        if (console) {
            terminal?.showPrompt()
            closeReader()
        } else {
            openReader(current)
        }
        applyMode()
    }

    private fun readerHasUnsent(): Boolean {
        val screen = reader ?: return false
        return Outbox.hasUnsent(screen.draft(), outboxes[screen.draftKey()])
    }

    private fun reloadText() {
        if (readerHasUnsent()) return
        textFailed = false
        if (reader != null && phoneView != null) {
            closeReader()
            applyMode()
        } else {
            textPage?.reload()
        }
    }

    override fun reload() {
        hub?.let { askPhoneView(it) }
        if (addresses!!.size > 1) {
            check(Reason.RELOAD, null)
        } else {
            web?.reload()
            reloadText()
            terminal?.reload()
        }
    }

    override fun scrollSpeed() {
        terminal?.toggleMeter()
    }

    override fun hubPages(path: String) {
        closeReader()
        closeTerminal()
        current = 0
        pagesOpen = true
        val address = hub
        if (address != null) {
            showPage(address, address + path, null)
        }
        updateScreen()
    }

    /** The Reader of a session, in place of its terminal. */
    private fun openReader(terminal: Long) {
        val address = hub
        val frame = content
        if (address == null || frame == null || terminal <= 0) {
            return // no address yet: showPage calls applyMode again
        }
        closeReader()
        closeTerminal()
        val key = addresses!![0] + "#" + terminal
        if (SessionBoard.useTextPage(phoneView, textFailed) && !Outbox.hasUnsent(drafts[key], outboxes[key])) {
            val page = newWebView()
            textPage = page
            readerTerminal = terminal
            frame.addView(page, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            page.loadUrl(address + SessionBoard.textPage(terminal), mapOf("X-Brain-Client" to HubCall.client))
            updateScreen()
            return
        }
        val screen = ReaderScreen(
            this, address, terminal, drafts, pendingSends,
            key, outboxes.getOrPut(key) { Outbox.Box() },
            this::sent,
        )
        reader = screen
        root.requestApplyInsets()
        readerTerminal = terminal
        frame.addView(screen, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        if (resumed) {
            screen.start() // else onResume starts it
        }
        updateScreen()
    }

    private fun closeReader() {
        textPage?.let {
            textPage = null
            readerTerminal = 0
            dropFiles()
            (it.parent as? ViewGroup)?.removeView(it)
            it.destroy()
            updateScreen()
        }
        val screen = reader ?: return
        screen.stop()
        drafts[addresses!![0] + "#" + readerTerminal] = screen.draft()
        (screen.parent as? ViewGroup)?.removeView(screen)
        reader = null
        readerTerminal = 0
        updateScreen()
    }

    /** A send ended: its bubble gets its mark, also when the Reader closed or opened again while it went. */
    private fun sent(key: String, local: Long, problem: String?) {
        pendingSends.remove(key)
        outboxes[key]?.find(local)?.let { Outbox.ended(it, problem, SystemClock.elapsedRealtime()) }
        val screen = reader
        if (screen != null && key == screen.draftKey()) {
            screen.finished(problem)
        }
    }

    /** The terminal of a hub page link on `origin` (/terminals/N), else 0. Also 0 for a Text page of the hub. */
    private fun terminalPage(url: String, origin: String?): Long {
        if (isTextPage(Uri.parse(url))) {
            return 0
        }
        if (!url.startsWith("http") || HubAddress.decide(url, origin) != HubAddress.Link.INSIDE) {
            return 0
        }
        return ReaderFeed.terminalOf(Uri.parse(url).path)
    }

    /** The Text page of the open session. Another session's page opens as that session. */
    private fun isTextPage(url: Uri): Boolean {
        return readerTerminal > 0 && ReaderFeed.terminalOf(url.path) == readerTerminal && url.query.orEmpty().split("&").containsAll(listOf("view=text", "embed=1"))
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

    override fun onStart() {
        super.onStart()
        started = true
        terminal?.start()
    }

    /** Not onPause: a dialog or a fold must not close the terminal's connection. */
    override fun onStop() {
        super.onStop()
        started = false
        terminal?.stop()
    }

    override fun onPause() {
        super.onPause()
        resumed = false
        reader?.stop()
        textPage?.onPause() // the page then asks the hub for nothing
        sessionsPane?.stop()
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        reader?.start()
        textPage?.onResume()
        sessionsPane?.start()
        hub?.let { askPhoneView(it, resumeReader = textFailed || reader != null) }
        // The network can change while the app is not on the screen.
        val all = addresses
        if (hub != null && all != null && all.size > 1) {
            check(Reason.RESUME, null)
        }
    }

    override fun onSaveInstanceState(out: Bundle) {
        super.onSaveInstanceState(out)
        val screen = reader
        if (screen != null) {
            drafts[addresses!![0] + "#" + readerTerminal] = screen.draft()
        }
        terminal?.let { drafts[terminalDraftKey(it.terminal)] = it.draft() }
        val keys = ArrayList<String>()
        val texts = ArrayList<String>()
        var size = 0
        // A failed send is saved in its draft, as the local bubbles live only in memory.
        for (key in drafts.keys + outboxes.keys) {
            val text = Outbox.saved(drafts[key], outboxes[key], SAVED_DRAFT_CHARS - size)
            if (text.isEmpty()) {
                continue // shortcut: a text past the limit is not saved; it stays while the activity lives
            }
            size += text.length
            keys.add(key)
            texts.add(text)
        }
        out.putStringArray("draftKeys", keys.toTypedArray())
        out.putStringArray("draftTexts", texts.toTypedArray())
        out.putLong("terminal", current)
        out.putBoolean("pages", pagesOpen)
        if (hub != null) {
            out.putString("address", hub)
            out.putString("node", node)
        }
        web?.saveState(out)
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
