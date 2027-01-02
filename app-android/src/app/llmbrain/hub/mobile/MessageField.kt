package app.llmbrain.hub.mobile

import android.content.Context
import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.EditText

/** Reader and Terminal use the same Return key on hardware and software keyboards. */
internal class MessageField(context: Context) : EditText(context) {
    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        val connection = super.onCreateInputConnection(outAttrs)
        // Android hides the Send action on multi-line fields.
        outAttrs.imeOptions = outAttrs.imeOptions and EditorInfo.IME_FLAG_NO_ENTER_ACTION.inv()
        return connection
    }

    fun onSend(submit: () -> Unit) {
        imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_EXTRACT_UI
        setOnEditorActionListener { _, action, event ->
            when (Outbox.enter(action == EditorInfo.IME_ACTION_SEND, event?.isShiftPressed,
                event?.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0)) {
                Outbox.Enter.SEND -> { submit(); true }
                Outbox.Enter.IGNORE -> true
                Outbox.Enter.DEFAULT -> false
            }
        }
    }
}
