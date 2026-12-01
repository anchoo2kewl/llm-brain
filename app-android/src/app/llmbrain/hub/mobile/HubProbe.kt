package app.llmbrain.hub.mobile

import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.nio.charset.StandardCharsets
import java.util.concurrent.Callable
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Asks each address of a hub, at the same time, which node it is. Do not call it on the main thread. */
internal object HubProbe {
    private const val TIMEOUT_MILLIS = 4000
    private const val MAX_REPLY = 256 * 1024

    fun ask(addresses: List<String>): List<HubAddress.Answer> {
        val calls = ArrayList<Callable<HubAddress.Answer>>()
        for (address in addresses) {
            calls.add(Callable { one(address) })
        }
        val out = ArrayList<HubAddress.Answer>()
        val pool = Executors.newFixedThreadPool(calls.size)
        try {
            // The limit also ends a slow name lookup, which the connection timeouts do not cover.
            for (done in pool.invokeAll(calls, (TIMEOUT_MILLIS + 1000).toLong(), TimeUnit.MILLISECONDS)) {
                if (!done.isCancelled) {
                    try {
                        out.add(done.get())
                    } catch (e: ExecutionException) {
                        // This address does not answer.
                    }
                }
            }
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
        } finally {
            pool.shutdownNow()
        }
        return out
    }

    private fun one(address: String): HubAddress.Answer {
        val start = System.nanoTime()
        val call = URL("$address/api/cluster/nodes").openConnection(Proxy.NO_PROXY) as HttpURLConnection
        try {
            call.connectTimeout = TIMEOUT_MILLIS
            call.readTimeout = TIMEOUT_MILLIS
            // A redirect must not send the question to another host.
            call.instanceFollowRedirects = false
            call.useCaches = false
            call.setRequestProperty("Accept", "application/json")
            if (call.responseCode != 200) {
                throw IOException("HTTP " + call.responseCode)
            }
            val body = ByteArrayOutputStream()
            call.inputStream.use { input ->
                val part = ByteArray(8192)
                var n = input.read(part)
                while (n >= 0) {
                    body.write(part, 0, n)
                    if (body.size() > MAX_REPLY) {
                        throw IOException("The reply is too large.")
                    }
                    n = input.read(part)
                }
            }
            val name: Any? = JSONObject(String(body.toByteArray(), StandardCharsets.UTF_8))
                .getJSONObject("self").opt("node")
            // getString would turn a JSON null into the text "null".
            if (name !is String || name.isEmpty()) {
                throw IOException("No node name.")
            }
            return HubAddress.Answer(address, name, (System.nanoTime() - start) / 1_000_000)
        } finally {
            call.disconnect()
        }
    }
}
