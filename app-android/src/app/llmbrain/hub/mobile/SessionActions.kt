package app.llmbrain.hub.mobile

import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.widget.Toast
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.EditText
import org.json.JSONObject
import java.net.URLEncoder

/** The session row's touch-and-hold menu. Stop and restart always ask first. */
internal object SessionActions {
    private val changing = mutableSetOf<Long>()

    fun show(activity: Activity, session: Session, origin: String?, open: () -> Unit, refresh: () -> Unit) {
        if (origin == null || changing.contains(session.id)) return
        val labels = mutableListOf("Open Session", "Rename…", "Copy Reference", "Open in Browser")
        val restart = SessionBoard.canRestart(session)
        if (restart) labels.add("Restart CLI…")
        labels.add("End Terminal…")
        AlertDialog.Builder(activity).setTitle(SessionBoard.title(session))
            .setItems(labels.toTypedArray()) { _, index ->
                when (labels[index]) {
                    "Open Session" -> open()
                    "Copy Reference" -> {
                        val clipboard = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                        clipboard.setPrimaryClip(ClipData.newPlainText("Session", "${SessionBoard.title(session)} (terminal ${session.id} on ${session.host})"))
                    }
                    "Open in Browser" -> {
                        try { activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("$origin/terminals/${session.id}"))) }
                        catch (_: ActivityNotFoundException) { Toast.makeText(activity, "No browser can open this link.", Toast.LENGTH_LONG).show() }
                    }
                    "Rename…" -> {
                        val field = EditText(activity)
                        field.setText(session.title)
                        AlertDialog.Builder(activity).setTitle("Rename session").setView(field)
                            .setNegativeButton("Cancel", null).setPositiveButton("Save") { _, _ ->
                                val title = field.text.toString().trim()
                                if (title.isEmpty()) return@setPositiveButton
                                val body = "title=" + URLEncoder.encode(title, "UTF-8")
                                change(activity, session, origin, "/terminals/${session.id}/rename", body, "application/x-www-form-urlencoded", refresh)
                            }.show()
                    }
                    else -> {
                        val end = labels[index] == "End Terminal…"
                        AlertDialog.Builder(activity).setTitle(if (end) "End terminal?" else "Restart CLI?")
                            .setMessage(if (end) "This stops the CLI. A parent with live child sessions must be ended from the Hub controls."
                                else "The current turn stops. The CLI starts again. It continues the conversation if the hub knows it, or else starts a new one.")
                            .setNegativeButton("Cancel", null).setPositiveButton(if (end) "End" else "Restart") { _, _ ->
                                change(activity, session, origin, "/api/terminals/${session.id}/${if (end) "close" else "restart"}", JSONObject().toString(), "application/json", refresh)
                            }.show()
                    }
                }
            }.show()
    }

    private fun change(activity: Activity, session: Session, origin: String, path: String, body: String, type: String, refresh: () -> Unit) {
        if (!changing.add(session.id)) return
        Thread {
            val error = try {
                HubCall.call(origin, "POST", path, body, contentType = type)
                null
            } catch (e: Exception) { HubCall.why(e) }
            activity.runOnUiThread {
                changing.remove(session.id)
                if (!activity.isFinishing && !activity.isDestroyed) {
                    if (error == null) refresh()
                    else AlertDialog.Builder(activity).setTitle("Could not change session").setMessage(error).setPositiveButton("OK", null).show()
                }
            }
        }.start()
    }
}
