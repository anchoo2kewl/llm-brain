package app.llmbrain.hub.mobile

import android.app.Activity
import android.graphics.Color
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.ScrollView
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.IOException

/**
 * The agent's question with one button per answer, above the terminal or the Reader. A tap presses the
 * choice's keys in the terminal. A choice that wants typed text then opens the input box (`typeAnswer`).
 * The rules are SessionBoard.answers; a question without them shows nothing, and the input box stays.
 */
internal class AnswerPanel(
    private val activity: Activity,
    private val origin: () -> String?,
    private val typeAnswer: () -> Unit,
) : LinearLayout(activity) {
    private val question = Look.text(activity, "", 15f, R.color.text, true)
    private val note = Look.text(activity, "", 13f, R.color.bad, false)
    private val buttons = LinearLayout(activity)
    private val scroll = Capped(activity)

    /** The question that shows, as SessionBoard.askKey, or "". */
    private var shown = ""

    /** Questions that were answered or hidden: hidden until the session asks another one. */
    private var done: Set<String> = emptySet()

    /** The open session, 0 for none. */
    private var open = 0L

    /** Questions whose keys are on the way: no second tap, also after a switch away and back. */
    private val sending = HashSet<String>()

    init {
        orientation = VERTICAL
        setBackgroundColor(Look.color(activity, R.color.card))
        val pad = dp(12)
        setPadding(pad, dp(8), dp(4), dp(8))
        val head = LinearLayout(activity)
        head.gravity = Gravity.CENTER_VERTICAL
        question.maxLines = 4
        question.ellipsize = TextUtils.TruncateAt.END
        head.addView(question, LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        val hide = Look.word(activity, "Hide")
        hide.contentDescription = "Hide the answers"
        hide.setOnClickListener {
            remember(shown)
            close()
        }
        head.addView(hide)
        addView(head)
        note.visibility = GONE
        addView(note)
        buttons.orientation = VERTICAL
        buttons.setPadding(0, 0, dp(8), 0)
        scroll.addView(buttons)
        addView(scroll)
        visibility = GONE
    }

    /** The open session, or null: no panel. A fold, a new list or a session switch comes here. */
    fun show(session: Session?) {
        val answers = if (session == null) emptyList() else SessionBoard.answers(session)
        val key = if (session == null) "" else SessionBoard.askKey(session)
        open = session?.id ?: 0L
        if (answers.isEmpty() || key in done) {
            close()
            return
        }
        visibility = VISIBLE
        if (key == shown) {
            return // the same question: keep the buttons, and a note on them
        }
        shown = key
        note.visibility = GONE
        question.text = SessionBoard.plainAsk(session!!.ask)
        buttons.removeAllViews()
        for (choice in answers) {
            buttons.addView(button(session.id, key, choice))
        }
        scroll.scrollTo(0, 0) // a new question starts at its first choice
    }

    /** The hub's new list: forget the answered questions that it no longer asks. */
    fun sessions(all: List<Session>) {
        done = SessionBoard.stillAsked(done, all)
    }

    private fun remember(key: String) {
        if (key.isNotEmpty()) {
            done = done + key
        }
    }

    private fun close() {
        visibility = GONE
        if (shown.isNotEmpty()) {
            shown = ""
        }
    }

    private fun button(terminal: Long, question: String, choice: Choice): View {
        val view = LinearLayout(activity)
        view.orientation = VERTICAL
        view.gravity = Gravity.CENTER_VERTICAL
        view.minimumHeight = dp(48)
        view.setPadding(dp(12), dp(8), dp(12), dp(8))
        view.background = Look.pressable(activity, Look.color(activity, R.color.background))
        view.isClickable = true
        view.isFocusable = true
        val label = Look.text(activity, choice.key + ". " + choice.label, 15f, R.color.accent, true)
        view.addView(label)
        if (choice.detail.isNotEmpty()) {
            val detail = Look.text(activity, choice.detail, 13f, R.color.muted, false)
            detail.setPadding(0, dp(4), 0, 0)
            view.addView(detail)
        }
        view.contentDescription = choice.label + if (choice.detail.isEmpty()) "" else ". " + choice.detail
        view.setOnClickListener { press(terminal, question, choice) }
        val params = LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        params.topMargin = dp(8)
        view.layoutParams = params
        return view
    }

    private fun press(terminal: Long, question: String, choice: Choice) {
        val from = origin() ?: return
        // The button's own question, not `shown`: a Hide in the same frame clears `shown` first.
        if (question != shown || question in done || !sending.add(question)) {
            return // one answer at a time: a second tap must not press more keys
        }
        note.visibility = GONE
        Thread {
            val problem = try {
                val keys = JSONArray()
                choice.keys.forEach { keys.put(it) }
                HubCall.call(from, "POST", "/api/terminals/$terminal/send", JSONObject().put("keys", keys).toString())
                null
            } catch (e: IOException) {
                // Also a reset can come after the hub pressed the keys: a second tap could answer the next prompt.
                "No answer from the hub: " + HubCall.why(e) + ". Check the terminal before you answer again."
            } catch (e: JSONException) {
                "Not sent. " + HubCall.why(e)
            }
            activity.runOnUiThread {
                sending.remove(question)
                if (problem == null) {
                    remember(question) // the keys went: also when the panel shows another question now
                }
                if (activity.isDestroyed || !isAttachedToWindow) {
                    return@runOnUiThread // the app left this hub: its panel is gone
                }
                if (problem == null) {
                    if (shown == question) {
                        close()
                    }
                    if (choice.text && open == terminal) {
                        typeAnswer() // also when a new list already closed the panel
                    }
                } else if (shown == question) {
                    note.text = problem
                    note.visibility = VISIBLE
                    announceForAccessibility(problem)
                }
            }
        }.start()
    }

    private fun dp(value: Int): Int {
        return Look.dp(activity, value)
    }

    /** The answers scroll in at most 40 % of the height they can have, so the terminal stays in view. */
    private class Capped(activity: Activity) : ScrollView(activity) {
        init {
            setBackgroundColor(Color.TRANSPARENT)
        }

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val cap = resources.displayMetrics.heightPixels * 2 / 5
            val size = MeasureSpec.getSize(heightMeasureSpec)
            val most = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) cap else size * 2 / 5
            super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(most, MeasureSpec.AT_MOST))
        }
    }
}
