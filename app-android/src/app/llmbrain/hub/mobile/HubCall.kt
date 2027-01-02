package app.llmbrain.hub.mobile

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.nio.charset.StandardCharsets

/** One request to the open hub, as HubProbe asks: no proxy, no redirect, a size limit. Not on the main thread. */
internal object HubCall {
    @Volatile var client = ""
    private const val TIMEOUT_MILLIS = 15000
    private const val SEND_TIMEOUT_MILLIS = 30000
    private const val MAX_REPLY = 32 * 1024 * 1024

    class Reply {
        var code = 0
        var body = ""
        var lastId = 0L
        var live = false
    }

    /** `anyStatus`: give an error status to the caller, which can try another route. Else an error status throws. */
    fun call(origin: String, method: String, path: String, json: String?, anyStatus: Boolean = false, contentType: String = "application/json"): Reply {
        val call = URL(origin + path).openConnection(Proxy.NO_PROXY) as HttpURLConnection
        try {
            call.connectTimeout = TIMEOUT_MILLIS
            // A send waits longer than the hub's own 20 s for the terminal.
            call.readTimeout = if (json != null) SEND_TIMEOUT_MILLIS else TIMEOUT_MILLIS
            call.instanceFollowRedirects = false
            call.setRequestProperty("X-Brain-Client", client)
            call.useCaches = false
            call.requestMethod = method
            if (json != null) {
                call.doOutput = true
                call.setRequestProperty("Content-Type", contentType)
                call.outputStream.use { out -> out.write(json.toByteArray(StandardCharsets.UTF_8)) }
            }
            val code = call.responseCode
            if (code / 100 != 2) {
                if (!anyStatus) {
                    throw IOException("HTTP $code")
                }
                val failed = Reply()
                failed.code = code
                return failed
            }
            val body = ByteArrayOutputStream()
            call.inputStream.use { input ->
                val part = ByteArray(16384)
                var n = input.read(part)
                while (n >= 0) {
                    body.write(part, 0, n)
                    if (body.size() > MAX_REPLY) {
                        throw IOException("The reply is too large.")
                    }
                    n = input.read(part)
                }
            }
            val reply = Reply()
            reply.code = code
            reply.body = String(body.toByteArray(), StandardCharsets.UTF_8)
            reply.lastId = try {
                call.getHeaderField("X-Last-Id").orEmpty().toLong()
            } catch (e: NumberFormatException) {
                0
            }
            reply.live = "true" == call.getHeaderField("X-Live")
            return reply
        } finally {
            call.disconnect()
        }
    }

    /** Some errors have no message. */
    fun why(e: Exception): String {
        val message = e.message
        return if (message.isNullOrEmpty()) e.javaClass.simpleName else message
    }
}
