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
import java.net.SocketTimeoutException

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

    /** A question that was answered or hidden: it stays hidden until the session asks another one. */
    private var done = ""
    private var sending = false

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
            done = shown
            visibility = GONE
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
        if (answers.isEmpty() || key == done) {
            visibility = GONE
            return
        }
        visibility = VISIBLE
        if (key == shown) {
            return // the same question: keep the buttons, and a note on them
        }
        shown = key
        sending = false
        note.visibility = GONE
        question.text = SessionBoard.plainAsk(session!!.ask)
        buttons.removeAllViews()
        for (choice in answers) {
            buttons.addView(button(session.id, choice))
        }
    }

    private fun button(terminal: Long, choice: Choice): View {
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
        view.setOnClickListener { press(terminal, choice) }
        val params = LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        params.topMargin = dp(8)
        view.layoutParams = params
        return view
    }

    private fun press(terminal: Long, choice: Choice) {
        val from = origin() ?: return
        if (sending) {
            return // one answer at a time: a second tap must not press more keys
        }
        sending = true
        val asked = shown
        note.visibility = GONE
        Thread {
            val problem = try {
                val keys = JSONArray()
                choice.keys.forEach { keys.put(it) }
                HubCall.call(from, "POST", "/api/terminals/$terminal/send", JSONObject().put("keys", keys).toString())
                null
            } catch (e: SocketTimeoutException) {
                "No answer from the hub. Check the terminal before you answer again." // the keys can have gone
            } catch (e: IOException) {
                "Not sent. " + HubCall.why(e)
            } catch (e: JSONException) {
                "Not sent. " + HubCall.why(e)
            }
            activity.runOnUiThread {
                if (activity.isDestroyed || asked != shown) {
                    return@runOnUiThread
                }
                sending = false
                if (problem == null) {
                    done = asked
                    visibility = GONE
                    if (choice.text) {
                        typeAnswer()
                    }
                } else {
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

    /** The answers scroll in at most 40 % of the window's height, so the terminal stays in view. */
    private class Capped(activity: Activity) : ScrollView(activity) {
        init {
            setBackgroundColor(Color.TRANSPARENT)
        }

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val cap = resources.displayMetrics.heightPixels * 2 / 5
            val size = MeasureSpec.getSize(heightMeasureSpec)
            val most = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) cap else minOf(size, cap)
            super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(most, MeasureSpec.AT_MOST))
        }
    }
}
