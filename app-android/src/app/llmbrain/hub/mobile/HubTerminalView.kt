package app.llmbrain.hub.mobile

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.InputType
import android.util.Log
import android.util.TypedValue
import android.view.ActionMode
import android.view.Choreographer
import android.view.GestureDetector
import android.view.HapticFeedbackConstants
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.view.ScaleGestureDetector
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.widget.OverScroller
import com.termux.terminal.KeyHandler
import com.termux.terminal.TerminalColors
import com.termux.terminal.TerminalEmulator
import com.termux.terminal.TerminalOutput
import com.termux.terminal.TerminalSession
import com.termux.terminal.TerminalSessionClient
import com.termux.terminal.TextStyle
import com.termux.view.TerminalRenderer
import java.nio.charset.StandardCharsets
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.ceil

/**
 * A native terminal screen: the Termux emulator parses the hub's bytes and the Termux renderer draws them. Bytes
 * come from any thread ([feed]) and are parsed on the main thread, at most once for each frame. A vertical drag
 * scrolls (with a glide after a flick), a pinch changes the text size, a tap shows the keyboard, and a long press
 * selects text to copy. Rows draw from [TerminalRowCache]: a frame records only the rows that changed.
 */
internal class HubTerminalView(context: Context, private val client: Client) : View(context) {
    interface Client {
        /**
         * Bytes for the hub. `typed`: the person sent them (keys, a paste); else they are the emulator's own answers
         * (cursor position, mouse reports), which can go silently when the link is down.
         */
        fun write(bytes: ByteArray, typed: Boolean)

        /** The grid changed. `final` is false while a pinch goes on: the hub gets only the last size. */
        fun gridChanged(grid: TerminalRules.Grid, final: Boolean)

        /** Ctrl was used, or set: the key row shows it. */
        fun ctrlChanged(on: Boolean)
    }

    private val main = Handler(Looper.getMainLooper())
    private val queue = ConcurrentLinkedQueue<ByteArray>()
    private val drainPosted = AtomicBoolean(false)
    private var emulator: TerminalEmulator? = null
    private var renderer: TerminalRenderer
    private var lineSpacing = 1
    private var firstRow = 0
    private var textSp: Float
    private var grid: TerminalRules.Grid? = null

    private var topRow = 0        // 0: the live screen; negative: so many rows back in the history
    private var dragRest = 0f     // drag pixels not yet used for a whole step
    private val scroller = OverScroller(context)
    private var flingY = 0
    private val rowCache = TerminalRowCache()

    private var selecting = false // a long press started a selection, and the finger is still down
    private var selection: IntArray? = null // column and row of the start, then of the end (rows as the emulator's)
    private var actions: ActionMode? = null

    // More > Scroll speed: frame times while the terminal moves, and the time from a scroll (or a wheel report) to
    // the frame that shows it. The frame callback runs only while the meter is on.
    private var meter = ScrollMeter()
    private var lastFrame = 0L
    private var meterShownAt = 0L
    private var scrollAt = 0L   // nanoTime of a scroll not yet on the screen, or 0
    private var answered = false // the scroll's change is drawn (history) or its answer came (wheel)
    private var touching = false
    private var accent = 0 // a dead key waits for the next key

    /** The meter's line, or null when it goes off. */
    var meterChanged: ((String?) -> Unit)? = null

    var metering = false
        set(value) {
            field = value
            meter = ScrollMeter()
            lastFrame = 0
            scrollAt = 0
            Choreographer.getInstance().removeFrameCallback(tick)
            if (value) {
                Choreographer.getInstance().postFrameCallback(tick)
            }
            meterChanged?.invoke(if (value) meter.summary(frameRate()) else null)
        }

    private val tick = object : Choreographer.FrameCallback {
        override fun doFrame(frameTimeNanos: Long) {
            if (!metering) {
                return
            }
            val interval = if (lastFrame == 0L) 0L else frameTimeNanos - lastFrame
            lastFrame = frameTimeNanos
            if ((touching || !scroller.isFinished) && interval > 0) {
                meter.frame(interval / 1e9)
            }
            val now = System.nanoTime()
            if (scrollAt != 0L && answered) {
                meter.latency((now - scrollAt) / 1e9)
                scrollAt = 0
            } else if (scrollAt != 0L && now - scrollAt > 2_000_000_000L) {
                scrollAt = 0 // no answer: tmux had no older text
            }
            if (now - meterShownAt > 250_000_000L) {
                meterShownAt = now
                meterChanged?.invoke(meter.summary(frameRate()))
            }
            Choreographer.getInstance().postFrameCallback(this)
        }
    }

    private fun frameRate(): Double {
        val rate = display?.refreshRate ?: 60f
        return if (rate > 0f) rate.toDouble() else 60.0
    }

    /** A scroll went out: the meter times it until the frame after its change. */
    private fun scrolled(drawnNow: Boolean) {
        if (metering && scrollAt == 0L) {
            scrollAt = System.nanoTime()
            answered = drawnNow
        }
    }

    /** Ctrl from the key row: the next typed key gets it. */
    var ctrl = false
        set(value) {
            field = value
            client.ctrlChanged(value)
        }

    init {
        isFocusable = true
        isFocusableInTouchMode = true
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        val pad = Look.dp(context, 4)
        setPadding(pad, pad, pad, 0)
        setBackgroundColor(BACKGROUND)
        textSp = TerminalRules.textSize(prefs().getFloat(TEXT_SIZE, TerminalRules.DEFAULT_TEXT_SP))
        renderer = newRenderer(textSp)
        prepareColours()
    }

    private fun prefs() = context.getSharedPreferences("terminal", Context.MODE_PRIVATE)

    private fun newRenderer(sp: Float): TerminalRenderer {
        val px = Math.round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, resources.displayMetrics))
        val font = Look.font(context, false)
        // The renderer keeps these two numbers to itself: the same sums as its constructor.
        val paint = Paint()
        paint.typeface = font
        paint.textSize = px.toFloat()
        lineSpacing = ceil(paint.fontSpacing.toDouble()).toInt()
        firstRow = lineSpacing + ceil(paint.ascent().toDouble()).toInt()
        return TerminalRenderer(px, font)
    }

    /** Bytes from the hub, on any thread. */
    fun feed(data: ByteArray) {
        queue.add(data)
        if (drainPosted.compareAndSet(false, true)) {
            main.post(drain)
        }
    }

    /** Parse what came, for at most 8 ms, then draw once. What is left goes in the next round. */
    private val drain: Runnable = object : Runnable {
        override fun run() {
            parse()
        }
    }

    private val symbols = PlainSymbols()

    private fun parse() {
        val term = emulator
        if (term == null) {
            drainPosted.set(false)
            return
        }
        val start = SystemClock.uptimeMillis()
        while (SystemClock.uptimeMillis() - start < DRAIN_MILLIS) {
            val bytes = symbols.next(queue.poll() ?: break)
            term.append(bytes, bytes.size)
        }
        drainPosted.set(false)
        if (!queue.isEmpty() && drainPosted.compareAndSet(false, true)) {
            main.post(drain)
        }
        if (scrollAt != 0L) {
            answered = true // the hub's answer to a wheel report: the next frame shows it
        }
        screenChanged(term)
    }

    /** Keep a scrolled-back view on the same lines while new lines come. */
    private fun screenChanged(term: TerminalEmulator) {
        val moved = term.scrollCounter
        term.clearScrollCounter()
        topRow = TerminalRules.topRowAfterOutput(topRow, moved, term.screen.activeTranscriptRows)
        if (moved != 0) {
            selection?.let {
                it[1] -= moved
                it[3] -= moved
            }
        }
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        updateGrid(true)
    }

    private fun updateGrid(final: Boolean) {
        val w = width - paddingLeft - paddingRight
        val h = height - paddingTop - paddingBottom
        if (w <= 0 || h <= 0) {
            return
        }
        val next = TerminalRules.grid(w, h, renderer.fontWidth, lineSpacing, firstRow)
        val term = emulator
        val cellWidth = ceil(renderer.fontWidth.toDouble()).toInt()
        if (term == null) {
            emulator = TerminalEmulator(output, next.cols, next.rows, cellWidth, lineSpacing, HISTORY_ROWS, sessionClient)
            if (!queue.isEmpty() && drainPosted.compareAndSet(false, true)) {
                main.post(drain)
            }
        } else if (next != grid) {
            clearSelection() // its columns and rows belong to the old grid: Copy would read past a row
            term.resize(next.cols, next.rows, cellWidth, lineSpacing)
            topRow = TerminalRules.topRow(topRow, 0, term.screen.activeTranscriptRows)
        }
        grid = next
        client.gridChanged(next, final)
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val term = emulator ?: return
        canvas.drawColor(term.mColors.mCurrentColors[TextStyle.COLOR_INDEX_BACKGROUND])
        canvas.save()
        canvas.translate(paddingLeft.toFloat(), paddingTop.toFloat())
        val s = ordered()
        // Reverse video: the renderer fills all it may draw on, which a row's recording cannot copy.
        if (canvas.isHardwareAccelerated && !term.isReverseVideo) {
            rowCache.draw(term, canvas, renderer, topRow, s, width - paddingLeft - paddingRight, lineSpacing, firstRow)
        } else if (s == null) {
            renderer.render(term, canvas, topRow, -1, -1, -1, -1)
        } else {
            renderer.render(term, canvas, topRow, s[1], s[3], s[0], s[2])
        }
        canvas.restore()
    }

    // Input.

    /** Send typed text. Ctrl from the key row applies to a single key. */
    fun type(text: CharSequence) {
        if (text.isEmpty()) {
            return
        }
        if (ctrl && text.length == 1) {
            ctrl = false
            val code = TerminalRules.control(text[0].code)
            if (code != null) {
                send(byteArrayOf(code.toByte()))
                return
            }
        }
        val term = emulator
        if (term != null && text.length > 1 && (text.contains('\n') || text.contains('\r'))) {
            // A pasted text with lines: the emulator wraps it as a bracketed paste when the program asked for that,
            // so the lines do not run one by one.
            pasting = true
            try {
                term.paste(text.toString())
            } finally {
                pasting = false
            }
            return
        }
        send(TerminalRules.typed(text).toByteArray(StandardCharsets.UTF_8))
    }

    private var pasting = false // the emulator writes a paste of the person: that is typed

    /** A key of the key row or the keyboard, by name ([TerminalRules.keyBytes]). */
    fun key(name: String) {
        accent = 0 // a key from the bar or the keyboard ends a dead key
        if (name == "ctrl") {
            ctrl = !ctrl
            return
        }
        val bytes = TerminalRules.keyBytes(name, emulator?.isCursorKeysApplicationMode == true) ?: return
        send(bytes.toByteArray(StandardCharsets.UTF_8))
    }

    /** What the person sends goes to the live screen: a scrolled-back view comes down. */
    private fun send(bytes: ByteArray) {
        if (topRow != 0) {
            topRow = 0
            invalidate()
        }
        client.write(bytes, true)
    }

    fun showKeyboard() {
        requestFocus()
        context.getSystemService(InputMethodManager::class.java)?.showSoftInput(this, 0)
    }

    override fun onCheckIsTextEditor(): Boolean {
        return true
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo?): InputConnection? {
        if (outAttrs != null) {
            // No suggestions and no autocorrect: a terminal needs each key as it is typed, as Termux does.
            outAttrs.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            outAttrs.imeOptions = EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_EXTRACT_UI
        }
        return object : BaseInputConnection(this, true) {
            override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                super.commitText(text, newCursorPosition)
                flush()
                return true
            }

            override fun finishComposingText(): Boolean {
                super.finishComposingText()
                flush()
                return true
            }

            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
                val box = editable
                if (box != null && box.isNotEmpty()) {
                    return super.deleteSurroundingText(beforeLength, afterLength)
                }
                repeat(beforeLength) { key("backspace") }
                return true
            }

            private fun flush() {
                val box = editable ?: return
                val text = box.toString()
                box.clear()
                type(text)
            }
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        // Back, volume and the like stay with Android: Termux's table would make Back an Escape.
        if (event == null || event.isSystem) {
            return super.onKeyDown(keyCode, event)
        }
        // Ctrl, Alt or Shift with an arrow (word moves): Termux's table has the modified sequences.
        val plain = (modifiers(event) and KeyHandler.KEYMOD_NUM_LOCK.inv()) == 0 || keyCode == KeyEvent.KEYCODE_TAB
        val name = if (!plain) null else when (keyCode) {
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> "enter"
            KeyEvent.KEYCODE_DEL -> "backspace"
            KeyEvent.KEYCODE_FORWARD_DEL -> "delete"
            KeyEvent.KEYCODE_TAB -> if (event.isShiftPressed) "stab" else "tab"
            KeyEvent.KEYCODE_ESCAPE -> "esc"
            KeyEvent.KEYCODE_DPAD_UP -> "up"
            KeyEvent.KEYCODE_DPAD_DOWN -> "down"
            KeyEvent.KEYCODE_DPAD_LEFT -> "left"
            KeyEvent.KEYCODE_DPAD_RIGHT -> "right"
            else -> null
        }
        if (name != null) {
            key(name)
            return true
        }
        val c = event.getUnicodeChar(event.metaState and KeyEvent.META_CTRL_MASK.inv() and KeyEvent.META_ALT_MASK.inv())
        // Page Up, F1 and modified special keys (Alt+Enter): Termux's table. A printable character goes to keyText.
        val term = emulator
        val special = if (term == null || !TerminalRules.usesKeyTable(c)) null else
            KeyHandler.getCode(keyCode, modifiers(event), term.isCursorKeysApplicationMode, term.isKeypadApplicationMode)
        if (special != null) {
            accent = 0
            send(special.toByteArray(StandardCharsets.UTF_8))
            return true
        }
        val modified = event.isCtrlPressed || event.isAltPressed
        val dead = c and KeyCharacterMap.COMBINING_ACCENT != 0
        val raw = c and KeyCharacterMap.COMBINING_ACCENT_MASK // getDeadChar wants Android's accent value
        val base = if (dead) TerminalRules.plainAccent(raw) else c
        if (dead && !modified) {
            // A dead key: the next key gets the accent.
            val next = raw
            val (now, waits) = TerminalRules.deadKey(accent, next, if (accent != 0) KeyCharacterMap.getDeadChar(accent, next) else 0)
            accent = waits
            if (now.isNotEmpty()) {
                type(now)
            }
            return true
        }
        val combined = if (accent != 0 && base != 0 && !modified) KeyCharacterMap.getDeadChar(accent, base) else 0
        val text = TerminalRules.keyText(base, accent, combined, event.isCtrlPressed, event.isAltPressed)
            ?: return super.onKeyDown(keyCode, event)
        accent = 0
        type(text)
        return true
    }

    private fun modifiers(event: KeyEvent): Int {
        var mod = 0
        if (event.isCtrlPressed) mod = mod or KeyHandler.KEYMOD_CTRL
        if (event.isAltPressed) mod = mod or KeyHandler.KEYMOD_ALT
        if (event.isShiftPressed) mod = mod or KeyHandler.KEYMOD_SHIFT
        if (event.isNumLockOn) mod = mod or KeyHandler.KEYMOD_NUM_LOCK // keypad digits stay digits
        return mod
    }

    // Touch.

    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(e: MotionEvent): Boolean {
            scroller.forceFinished(true)
            dragRest = 0f
            return true
        }

        override fun onSingleTapUp(e: MotionEvent): Boolean {
            if (selection != null) {
                clearSelection()
            } else if (!openLink(e)) {
                showKeyboard()
            }
            return true
        }

        override fun onScroll(e1: MotionEvent?, e2: MotionEvent, distanceX: Float, distanceY: Float): Boolean {
            if (!scale.isInProgress && e2.pointerCount == 1) {
                drag(-distanceY) // the finger moves down: older lines
            }
            return true
        }

        override fun onFling(e1: MotionEvent?, e2: MotionEvent, velocityX: Float, velocityY: Float): Boolean {
            if (scale.isInProgress || e2.pointerCount > 1) {
                return true
            }
            flingY = 0
            scroller.fling(0, 0, 0, velocityY.toInt(), 0, 0, -FLING_LIMIT, FLING_LIMIT)
            postOnAnimation(glide)
            return true
        }

        override fun onLongPress(e: MotionEvent) {
            val at = cell(e) ?: return
            clearSelection()
            selecting = true
            selection = intArrayOf(at[0], at[1], at[0], at[1])
            performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            invalidate()
        }
    })

    private val glide = object : Runnable {
        override fun run() {
            if (!scroller.computeScrollOffset()) {
                return
            }
            val y = scroller.currY
            drag((y - flingY).toFloat())
            flingY = y
            postOnAnimation(this)
        }
    }

    private val scale = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        private var pinch = 0f

        override fun onScaleBegin(detector: ScaleGestureDetector): Boolean {
            pinch = textSp
            scroller.forceFinished(true)
            return true
        }

        override fun onScale(detector: ScaleGestureDetector): Boolean {
            pinch = TerminalRules.textSize(pinch * detector.scaleFactor)
            setTextSize(pinch, false)
            return true
        }

        override fun onScaleEnd(detector: ScaleGestureDetector) {
            prefs().edit().putFloat(TEXT_SIZE, textSp).apply()
            updateGrid(true)
        }
    })

    /** A new text size; the renderer is fixed, so a new one. Half steps: a pinch must not make one each event. */
    private fun setTextSize(sp: Float, final: Boolean) {
        val next = Math.round(TerminalRules.textSize(sp) * 2) / 2f
        if (next == textSp) {
            return
        }
        textSp = next
        renderer = newRenderer(next)
        updateGrid(final)
    }

    override fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_SCROLL && !selecting && emulator != null) {
            val vertical = event.getAxisValue(MotionEvent.AXIS_VSCROLL)
            if (vertical != 0f) {
                scroller.forceFinished(true)
                drag(vertical * ViewConfiguration.get(context).scaledVerticalScrollFactor)
                return true
            }
        }
        return super.onGenericMotionEvent(event)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> touching = true
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> touching = false
        }
        scale.onTouchEvent(event)
        if (selecting) {
            when (event.actionMasked) {
                MotionEvent.ACTION_MOVE -> cell(event)?.let { at ->
                    selection?.let {
                        it[2] = at[0]
                        it[3] = at[1]
                    }
                    invalidate()
                }
                MotionEvent.ACTION_UP -> {
                    selecting = false
                    offerCopy()
                }
                MotionEvent.ACTION_CANCEL -> {
                    selecting = false
                    clearSelection()
                }
            }
            return true
        }
        // All events, also the second finger's: that cancels a long press, so a slow pinch never selects.
        gestures.onTouchEvent(event)
        return true
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        clearSelection()
        scroller.forceFinished(true)
        removeCallbacks(glide)
        main.removeCallbacks(drain)
        drainPosted.set(false)
        rowCache.clear()
        Choreographer.getInstance().removeFrameCallback(tick)
    }

    /** A drag of `px` pixels; positive goes to older lines. */
    private fun drag(px: Float) {
        val term = emulator ?: return
        val mode = TerminalRules.scroll(term.isMouseTrackingActive, term.isAlternateBufferActive)
        val (n, rest) = TerminalRules.steps(dragRest + px, TerminalRules.stepPixels(mode, lineSpacing))
        dragRest = rest
        if (n == 0) {
            return
        }
        when (mode) {
            TerminalRules.Scroll.WHEEL -> {
                // The middle of the screen, as the iPhone script sends: one pane in tmux.
                val button = if (n > 0) TerminalEmulator.MOUSE_WHEELUP_BUTTON else TerminalEmulator.MOUSE_WHEELDOWN_BUTTON
                repeat(abs(n)) { term.sendMouseEvent(button, term.mColumns / 2 + 1, term.mRows / 2 + 1, true) }
                scrolled(false)
            }
            TerminalRules.Scroll.ARROWS -> repeat(abs(n)) { key(if (n > 0) "up" else "down") }
            TerminalRules.Scroll.HISTORY -> {
                val next = TerminalRules.topRow(topRow, -n, term.screen.activeTranscriptRows)
                if (next != topRow) {
                    topRow = next
                    scrolled(true)
                    invalidate()
                } else {
                    scroller.forceFinished(true) // at an end: the glide stops
                }
            }
        }
    }

    /** The cell under a touch: column, then row as the emulator counts (negative in the history). */
    private fun cell(e: MotionEvent): IntArray? {
        val term = emulator ?: return null
        val col = ((e.x - paddingLeft) / renderer.fontWidth).toInt().coerceIn(0, term.mColumns - 1)
        val row = ((e.y - paddingTop) / lineSpacing).toInt().coerceIn(0, term.mRows - 1) + topRow
        return intArrayOf(col, row)
    }

    /** Join only soft-wrapped rows. A printed newline must never join two different links. */
    fun linkText(): String {
        val term = emulator ?: return ""
        val first = topRow.coerceIn(-term.screen.activeTranscriptRows, 0)
        val rows = TerminalRules.wrappedRows(first, first + term.mRows - 1, -term.screen.activeTranscriptRows,
            term.mRows - 1, term.screen::getLineWrap)
        return term.screen.getSelectedText(0, rows.first, term.mColumns - 1, rows.last)
    }

    private fun openLink(event: MotionEvent): Boolean {
        val term = emulator ?: return false
        val at = cell(event) ?: return false
        val screen = term.screen
        if (screen.getSelectedText(at[0], at[1], at[0], at[1]).isBlank()) return false
        val rows = TerminalRules.wrappedRows(at[1], at[1], -screen.activeTranscriptRows, term.mRows - 1, screen::getLineWrap)
        val text = screen.getSelectedText(0, rows.first, term.mColumns - 1, rows.last)
        val prefix = screen.getSelectedText(0, rows.first, at[0], at[1])
        val link = TerminalRules.webLink(text, prefix.length - 1) ?: return false
        try {
            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link)))
        } catch (_: ActivityNotFoundException) {
            Toast.makeText(context, "No browser can open this link.", Toast.LENGTH_LONG).show()
        }
        return true
    }

    /** The selection with its start before its end, or null. */
    private fun ordered(): IntArray? {
        val s = selection ?: return null
        return if (s[3] < s[1] || (s[3] == s[1] && s[2] < s[0])) intArrayOf(s[2], s[3], s[0], s[1]) else s
    }

    private fun clearSelection() {
        selection = null
        actions?.finish()
        actions = null
        invalidate()
    }

    private fun offerCopy() {
        actions = startActionMode(object : ActionMode.Callback2() {
            override fun onCreateActionMode(mode: ActionMode?, menu: Menu?): Boolean {
                menu?.add(0, 1, 0, "Copy")
                return true
            }

            override fun onPrepareActionMode(mode: ActionMode?, menu: Menu?): Boolean {
                return false
            }

            override fun onActionItemClicked(mode: ActionMode?, item: MenuItem?): Boolean {
                val term = emulator
                val s = ordered()
                if (term != null && s != null) {
                    copy(term.getSelectedText(s[0], s[1], s[2], s[3]))
                }
                mode?.finish()
                return true
            }

            override fun onDestroyActionMode(mode: ActionMode?) {
                actions = null
                selection = null
                invalidate()
            }

            override fun onGetContentRect(mode: ActionMode?, view: View?, outRect: Rect?) {
                val s = ordered() ?: return
                val top = paddingTop + (s[1] - topRow) * lineSpacing
                outRect?.set(0, top, width, top + lineSpacing)
            }
        }, ActionMode.TYPE_FLOATING)
    }

    private fun copy(text: String?) {
        if (text.isNullOrEmpty()) {
            return
        }
        context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("Terminal", text))
    }

    // Accessibility: TalkBack, and uiautomator in the screenshot job, read the text on the screen.

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo?) {
        super.onInitializeAccessibilityNodeInfo(info)
        if (info == null) {
            return
        }
        info.className = "android.widget.TextView"
        info.contentDescription = "Terminal"
        val term = emulator ?: return
        info.text = term.screen.getSelectedText(0, topRow, term.mColumns, topRow + term.mRows - 1)
    }

    // The emulator's two callbacks. It calls them on the main thread, from append.

    private val output = object : TerminalOutput() {
        override fun write(data: ByteArray?, offset: Int, count: Int) {
            if (data != null) {
                client.write(data.copyOfRange(offset, offset + count), pasting)
            }
        }

        override fun titleChanged(oldTitle: String?, newTitle: String?) {}

        // tmux has set-clipboard on: its copy comes as OSC 52, and goes to the phone's clipboard.
        override fun onCopyTextToClipboard(text: String?) {
            copy(text)
        }

        override fun onPasteTextFromClipboard() {
            val clip = context.getSystemService(ClipboardManager::class.java)?.primaryClip
            val text = if (clip != null && clip.itemCount > 0) clip.getItemAt(0).coerceToText(context) else null
            if (text != null) {
                emulator?.paste(text.toString())
            }
        }

        override fun onBell() {}

        override fun onColorsChanged() {
            invalidate()
        }
    }

    private val sessionClient = object : TerminalSessionClient {
        override fun onTextChanged(session: TerminalSession?) {}
        override fun onTitleChanged(session: TerminalSession?) {}
        override fun onSessionFinished(session: TerminalSession?) {}
        override fun onCopyTextToClipboard(session: TerminalSession?, text: String?) {}
        override fun onPasteTextFromClipboard(session: TerminalSession?) {}
        override fun onBell(session: TerminalSession?) {}
        override fun onColorsChanged(session: TerminalSession?) {}
        override fun onTerminalCursorStateChange(state: Boolean) {}
        override fun getTerminalCursorStyle(): Int? = null
        override fun logError(tag: String?, message: String?) {
            Log.e(LOG_TAG, message ?: "")
        }
        override fun logWarn(tag: String?, message: String?) {
            Log.w(LOG_TAG, message ?: "")
        }
        override fun logInfo(tag: String?, message: String?) {}
        override fun logDebug(tag: String?, message: String?) {}
        override fun logVerbose(tag: String?, message: String?) {}
        override fun logStackTraceWithMessage(tag: String?, message: String?, e: Exception?) {
            Log.e(LOG_TAG, message ?: "", e)
        }
        override fun logStackTrace(tag: String?, e: Exception?) {
            Log.e(LOG_TAG, "", e)
        }
    }

    private companion object {
        const val LOG_TAG = "HubTerminal"
        const val TEXT_SIZE = "textSp"
        const val HISTORY_ROWS = 5000
        const val DRAIN_MILLIS = 8L
        const val FLING_LIMIT = 1_000_000
        const val BACKGROUND = 0xFF0D1117.toInt() // R.color.terminal
        const val FOREGROUND = 0xFFE6EDF3.toInt() // the hub's dark terminal (termpane.js)
        var coloured = false

        /**
         * The app's terminal colours, set once in Termux's shared scheme, which each emulator copies. The 15
         * colours after black get the iPhone's least contrast (4.5) on the background. The renderer has no hook
         * for each cell, so black (used for text on a colour) and the 256-colour and RGB colours stay as sent.
         */
        fun prepareColours() {
            if (coloured) {
                return
            }
            coloured = true
            val colours = TerminalColors.COLOR_SCHEME.mDefaultColors
            colours[TextStyle.COLOR_INDEX_FOREGROUND] = FOREGROUND
            colours[TextStyle.COLOR_INDEX_BACKGROUND] = BACKGROUND
            colours[TextStyle.COLOR_INDEX_CURSOR] = FOREGROUND
            for (i in 1..15) {
                colours[i] = TerminalRules.minimumContrast(colours[i], BACKGROUND, 4.5)
            }
        }
    }
}
