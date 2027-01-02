package app.llmbrain.hub.mobile

import android.os.Handler
import android.os.Looper
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONException
import org.json.JSONObject
import java.io.IOException
import java.net.Proxy
import java.util.concurrent.TimeUnit

/**
 * The websocket of one hub terminal (`/terminals/{id}/ws`), as brain-attach uses it: bytes both ways, a resize as
 * a JSON text frame, and after a close the terminal's status decides between "ended" and a reconnect
 * ([TerminalRules.afterClose]). The hub's tmux draws the screen again on each attach.
 * Call every method on the main thread. [Listener.bytes] comes on OkHttp's thread; the others on the main thread.
 */
internal class TerminalLink(private val origin: () -> String?, private val id: Long, private val listener: Listener) {
    interface Listener {
        /** Terminal bytes, on OkHttp's thread. */
        fun bytes(data: ByteArray)

        /** A line to show over the terminal; empty when all is well. */
        fun note(text: String)

        /** The terminal is gone: no more reconnects. */
        fun ended(text: String)

        /** The first bytes of an attach came, on the main thread: the terminal is connected. */
        fun connected()
    }

    private val main = Handler(Looper.getMainLooper())
    private var socket: WebSocket? = null
    // Changes with each socket, so a late callback of an old one is dropped. OkHttp's thread reads it too.
    @Volatile
    private var generation = 0
    private var wanted = false
    private var tries = 0
    private var shown = ""
    private var grid = TerminalRules.Grid(TerminalRules.MIN_CELLS, TerminalRules.MIN_CELLS)
    private var retry: Runnable? = null

    /** True while a socket is open. */
    var live = false
        private set

    /** Connect with this grid, or send it as a resize when connected. */
    fun start(size: TerminalRules.Grid) {
        if (wanted) {
            resize(size)
            return
        }
        grid = size
        wanted = true
        connect()
    }

    /** Close the socket. The emulator keeps its screen; [start] attaches again. */
    fun stop() {
        wanted = false
        generation++
        retry?.let { main.removeCallbacks(it) }
        retry = null
        socket?.close(1000, null)
        socket = null
        live = false
    }

    /** False when there is no open socket: the caller tells the person that the key did not go. */
    fun send(bytes: ByteArray): Boolean {
        val open = socket ?: return false
        return live && open.send(bytes.toByteString())
    }

    fun resize(size: TerminalRules.Grid) {
        grid = size
        if (live) {
            socket?.send(TerminalRules.resizeFrame(size.cols, size.rows))
        }
    }

    /** Close and attach again now, as the More menu's Reload does. */
    fun reconnect() {
        stop()
        tries = 0
        start(grid)
    }

    private fun connect() {
        val hub = origin()
        val url = hub?.let { TerminalRules.socketUrl(it, id, grid.cols, grid.rows) }
        // The hub must stay on loopback or the tailnet (HubAddress), as for every page.
        if (hub == null || url == null || HubAddress.decide(hub + TerminalRules.statusPath(id), hub) != HubAddress.Link.INSIDE) {
            closed(0, "", "No hub address.")
            return
        }
        val mine = ++generation
        var heard = false
        // No Origin header: the hub refuses a websocket from another site, and the app is no site.
        socket = CLIENT.newWebSocket(Request.Builder().url(url).header("X-Brain-Client", HubCall.client).build(), object : WebSocketListener() {
            // Open before the first bytes are parsed: the emulator's answer to a query in them must go out.
            override fun onOpen(webSocket: WebSocket, response: Response) {
                main.post { if (mine == generation) opened() }
            }

            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                if (mine != generation) {
                    return // a socket that was stopped or replaced: its late bytes must not mix in
                }
                listener.bytes(bytes.toByteArray())
                if (!heard) {
                    heard = true
                    main.post { if (mine == generation) heardFirst() }
                }
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                // Text frames are control from the hub. The terminal needs none of them today.
                if (!heard) {
                    heard = true
                    main.post { if (mine == generation) heardFirst() }
                }
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(1000, null)
                main.post { if (mine == generation) closed(code, reason, null) }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                main.post { if (mine == generation) closed(0, "", null) }
            }
        })
    }

    private fun opened() {
        live = true
        // The grid can change while the socket opens.
        socket?.send(TerminalRules.resizeFrame(grid.cols, grid.rows))
    }

    /** The attach worked: as brain-attach does, the next close starts the backoff again. */
    private fun heardFirst() {
        tries = 0
        listener.connected()
        if (shown.isNotEmpty()) {
            shown = ""
            listener.note("")
        }
    }

    /** Ask the hub for the terminal's status, then show the reason and reconnect, or stop. */
    private fun closed(code: Int, reason: String, problem: String?) {
        socket = null
        live = false
        if (!wanted) {
            return
        }
        val mine = ++generation
        val hub = origin()
        Thread {
            // No question to an address that did not pass HubAddress.
            val status = if (hub == null || problem != null) null else status(hub)
            main.post {
                if (mine != generation || !wanted) {
                    return@post
                }
                val next = TerminalRules.afterClose(code, reason, status, tries)
                val text = problem ?: next.message
                if (next.ended) {
                    wanted = false
                    listener.ended(text)
                    return@post
                }
                if (text != shown) { // once for each change, not on every retry
                    shown = text
                    listener.note(text)
                }
                tries++
                val again = Runnable {
                    retry = null
                    if (mine == generation && wanted) {
                        connect()
                    }
                }
                retry = again
                main.postDelayed(again, next.waitMillis)
            }
        }.start()
    }

    /** A JSON text field; a JSON null is missing (optString gives the text "null"). */
    private fun text(body: JSONObject, name: String): String = if (body.isNull(name)) "" else body.optString(name, "")

    private fun status(hub: String): TerminalRules.Status? {
        return try {
            val reply = HubCall.call(hub, "GET", TerminalRules.statusPath(id), null)
            val body = JSONObject(reply.body)
            val status = text(body, "status")
            if (status.isEmpty()) {
                return null // not a status: the hub did not answer
            }
            TerminalRules.Status(
                status, text(body, "error"),
                if (body.has("host_live") && !body.isNull("host_live")) body.optBoolean("host_live") else null,
            )
        } catch (e: IOException) {
            null
        } catch (e: JSONException) {
            null
        }
    }

    private companion object {
        /** One client for all terminals. The hub is on loopback or the tailnet: no proxy, no redirect. */
        val CLIENT: OkHttpClient = OkHttpClient.Builder()
            .proxy(Proxy.NO_PROXY)
            .followRedirects(false)
            .followSslRedirects(false)
            .connectTimeout(20, TimeUnit.SECONDS)
            // A dropped network (or a phone that slept) often leaves the socket open with nothing on it.
            .pingInterval(15, TimeUnit.SECONDS)
            .build()
    }
}
