package app.llmbrain.hub.mobile

import android.app.DownloadManager
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.webkit.URLUtil
import android.widget.Toast

/** A file that a hub page offers: only from the open hub, into Downloads, with the system's download service. */
internal object HubDownload {
    fun save(context: Context, url: String, disposition: String?, type: String?, hub: String?) {
        if (!url.startsWith("http") || HubAddress.decide(url, hub) != HubAddress.Link.INSIDE) {
            Toast.makeText(context, "This file cannot be saved.", Toast.LENGTH_SHORT).show()
            return
        }
        val file = URLUtil.guessFileName(url, disposition, type)
        try {
            val request = DownloadManager.Request(Uri.parse(url))
                .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, file)
            context.getSystemService(DownloadManager::class.java).enqueue(request)
            Toast.makeText(context, "Saving $file to Downloads", Toast.LENGTH_SHORT).show()
        } catch (e: RuntimeException) {
            // A bad file name, no storage, or a disabled download service.
            Toast.makeText(context, "This file cannot be saved.", Toast.LENGTH_SHORT).show()
        }
    }
}
