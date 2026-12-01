package app.llmbrain.hub.mobile

import java.net.InetAddress
import java.net.URI
import java.net.URISyntaxException
import java.net.UnknownHostException
import java.util.Locale
import java.util.regex.Pattern

/**
 * Where the app may talk to, and what it does with a link. The same rules as HubURL.swift in app-mac and
 * LinkPolicy.swift in app-ios. This file has no Android code, so a JDK and the Kotlin compiler can test it.
 */
object HubAddress {
    const val DENY_HINT =
        "The hub must stay on loopback or the tailnet: use 127.0.0.1, a 100.64.0.0/10 address or a *.ts.net name."

    enum class Link { INSIDE, EXTERNAL, BLOCK }

    // Scheme and authority only. The path of a web view link can hold characters that java.net.URI refuses.
    private val ORIGIN_PART = Pattern.compile("^([A-Za-z][A-Za-z0-9+.-]*://[^/?#]*)")
    private val IPV4 = Pattern.compile("^(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})$")

    /** Check a hub URL and return its origin, for example `http://127.0.0.1:8787`. */
    fun validate(input: String): String {
        // Java's trim: it removes only the characters up to U+0020.
        val part = ORIGIN_PART.matcher(input.trim { it <= ' ' })
        if (!part.find()) {
            throw IllegalArgumentException("Enter a full URL, for example http://127.0.0.1:8787")
        }
        val uri = try {
            URI(part.group(1))
        } catch (e: URISyntaxException) {
            throw IllegalArgumentException("Not a valid URL.")
        }
        val scheme = uri.scheme.lowercase(Locale.ROOT)
        if (scheme != "http" && scheme != "https") {
            throw IllegalArgumentException("Only http and https hub URLs are allowed.")
        }
        if (uri.rawUserInfo != null) {
            throw IllegalArgumentException("A hub URL must not contain a user name or password.")
        }
        val uriHost: String? = uri.host
        if (uriHost == null || uriHost.isEmpty()) {
            throw IllegalArgumentException("The URL has no host.")
        }
        if (!hostAllowed(uriHost)) {
            throw IllegalArgumentException("Host " + uriHost + " is not allowed. " + DENY_HINT)
        }
        val port = uri.port
        if (port == 0 || port > 65535) {
            throw IllegalArgumentException("Not a valid port.")
        }
        var host = uriHost.lowercase(Locale.ROOT)
        while (host.endsWith(".")) {
            host = host.substring(0, host.length - 1)
        }
        if (host.contains(":")) {
            host = "[" + canonicalIpv6(host) + "]"
        }
        val defaultPort = if (scheme == "https") 443 else 80
        return scheme + "://" + host + (if (port == -1 || port == defaultPort) "" else ":$port")
    }

    /** The addresses of one hub as a person types them (spaces, commas or new lines). All must be permitted. */
    fun parseList(typed: String): List<String> {
        val out = ArrayList<String>()
        for (raw in typed.split(Regex("[\\s,]+"))) {
            if (raw.isNotEmpty()) {
                val origin = validate(raw)
                if (!out.contains(origin)) {
                    out.add(origin)
                }
            }
        }
        if (out.isEmpty()) {
            throw IllegalArgumentException("Enter a full URL, for example http://127.0.0.1:8787")
        }
        return out
    }

    /** The saved hubs: one hub on each line, its addresses with spaces between them. The first one names the hub. */
    fun decodeHubs(saved: String): List<List<String>> {
        val out = ArrayList<List<String>>()
        for (line in saved.split("\n")) {
            val hub = ArrayList<String>()
            for (address in line.split(" ")) {
                try {
                    if (validate(address) == address) {
                        hub.add(address)
                    }
                } catch (e: IllegalArgumentException) {
                    // A saved address must still pass the allow list.
                }
            }
            if (hub.isNotEmpty()) {
                out.add(hub)
            }
        }
        return out
    }

    fun encodeHubs(hubs: List<List<String>>): String {
        return hubs.joinToString("\n") { it.joinToString(" ") }
    }

    /** The new hub goes first. It replaces each saved hub that has one of its addresses. */
    fun adding(hub: List<String>, hubs: List<List<String>>): List<List<String>> {
        val out = ArrayList<List<String>>()
        out.add(hub)
        for (other in hubs) {
            if (other.none { it in hub }) {
                out.add(other)
            }
        }
        return out
    }

    /**
     * The saved hubs plus the hubs of a hubs.txt file in a local build. A line is read like typed addresses; a
     * line with a refused address is left out. Null when the file has no permitted line.
     */
    fun preset(file: String, saved: List<List<String>>): List<List<String>>? {
        val added = ArrayList<List<String>>()
        for (line in file.split(Regex("\\R"))) {
            try {
                added.add(parseList(line))
            } catch (e: IllegalArgumentException) {
                // An empty line, or an address that is not permitted.
            }
        }
        if (added.isEmpty()) {
            return null
        }
        var out = saved
        for (i in added.indices.reversed()) {
            out = adding(added[i], out)
        }
        return out
    }

    /** One address that answered, and the node name it gave. */
    class Answer(val address: String, val node: String, val millis: Long)

    /**
     * The address to use, or null. A switch loads the page again, so `current` stays while it answers as the
     * same hub. Else the fastest answer from the expected node. With no node known yet, the first address's answer
     * decides, else the fastest's: an address that answers as another node is never used. The same rule as
     * RoutePick.swift and HubRoute.choose in app-ios.
     */
    fun choose(answers: List<Answer>, first: String, expected: String?, current: String?): Answer? {
        var want = expected
        if (want == null) {
            var decides: Answer? = null
            for (a in answers) {
                if (a.address == first) {
                    decides = a
                    break
                }
                if (decides == null || a.millis < decides.millis) {
                    decides = a
                }
            }
            if (decides == null) {
                return null
            }
            want = decides.node
        }
        var best: Answer? = null
        for (a in answers) {
            if (a.node == want && a.address == current) {
                return a
            }
            if (a.node == want && (best == null || a.millis < best.millis)) {
                best = a
            }
        }
        return best
    }

    /** The first page of a hub: the CLI view (sessions and terminals), not the hub's home page. */
    const val START = "/workspace"

    /** The same page on another address of the hub, else its first page. */
    fun moved(page: String?, from: String?, to: String): String {
        if (page != null && page.startsWith("http") && decide(page, from) == Link.INSIDE) {
            val part = ORIGIN_PART.matcher(page)
            if (part.find()) {
                val rest = page.substring(part.end())
                return to + (if (rest.startsWith("/")) rest else "/$rest")
            }
        }
        return to + START
    }

    /** Loopback, Tailscale CGNAT (100.64.0.0/10), Tailscale IPv6 (fd7a:115c:a1e0::/48) and *.ts.net. */
    internal fun hostAllowed(rawHost: String): Boolean {
        var host = rawHost.replace("[", "").replace("]", "").lowercase(Locale.ROOT)
        val v4 = IPV4.matcher(host)
        if (v4.matches()) {
            val b = IntArray(4)
            for (i in 0 until 4) {
                val octet = v4.group(i + 1)!!
                b[i] = octet.toInt()
                // A leading zero is refused: a web view reads "064" as octal 52, which is another host.
                if (b[i] > 255 || (octet.length > 1 && octet.startsWith("0"))) {
                    return false
                }
            }
            return b[0] == 127 || (b[0] == 100 && (b[1] and 0xC0) == 64)
        }
        if (host.contains(":")) {
            // Only IPv6 literal characters, so getByName never asks DNS.
            if (!host.matches(Regex("[0-9a-f:.]+"))) {
                return false
            }
            val a = try {
                InetAddress.getByName(host).address
            } catch (e: UnknownHostException) {
                return false
            }
            if (a.size != 16) {
                return false
            }
            var loopback = a[15].toInt() == 1
            for (i in 0 until 15) {
                loopback = loopback and (a[i].toInt() == 0)
            }
            val tailscale = intArrayOf(0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0)
            var tailnet = true
            for (i in tailscale.indices) {
                tailnet = tailnet and ((a[i].toInt() and 0xff) == tailscale[i])
            }
            return loopback || tailnet
        }
        while (host.endsWith(".")) {
            host = host.substring(0, host.length - 1)
        }
        return host.matches(Regex("[a-z0-9.-]+")) && host.length > ".ts.net".length && host.endsWith(".ts.net") &&
            !host.startsWith(".") && !host.contains("..")
    }

    /** The short form that web views use: lower case, and "::" for the first longest run of two or more zero groups. */
    private fun canonicalIpv6(host: String): String {
        val a = try {
            InetAddress.getByName(host.replace("[", "").replace("]", "")).address
        } catch (e: UnknownHostException) {
            throw IllegalArgumentException("Not a valid URL.")
        }
        val group = IntArray(8)
        for (i in 0 until 8) {
            group[i] = ((a[2 * i].toInt() and 0xff) shl 8) or (a[2 * i + 1].toInt() and 0xff)
        }
        var start = -1
        var length = 1
        for (i in 0 until 8) {
            var end = i
            while (end < 8 && group[end] == 0) {
                end++
            }
            if (end - i > length) {
                start = i
                length = end - i
            }
        }
        val out = StringBuilder()
        var i = 0
        while (i < 8) {
            if (i == start) {
                out.append("::")
                i += length
                continue
            }
            if (out.isNotEmpty() && out[out.length - 1] != ':') {
                out.append(':')
            }
            out.append(Integer.toHexString(group[i]))
            i++
        }
        return out.toString()
    }

    /**
     * True for a full page that must not load. Android does not ask shouldOverrideUrlLoading about a form that
     * uses POST, so the app also checks each page request.
     */
    fun blocksPage(url: String, hub: String?, mainFrame: Boolean): Boolean {
        return mainFrame && decide(url, hub) != Link.INSIDE
    }

    /** What the web view does with a link. `hub` is an origin from [validate]. */
    fun decide(url: String, hub: String?): Link {
        val colon = url.indexOf(':')
        val scheme = if (colon < 0) "" else url.substring(0, colon).lowercase(Locale.ROOT)
        return when (scheme) {
            "http", "https" ->
                try {
                    if (validate(url) == hub) Link.INSIDE else Link.EXTERNAL
                } catch (e: IllegalArgumentException) {
                    Link.EXTERNAL
                }
            "about" -> Link.INSIDE
            "mailto", "tel" -> Link.EXTERNAL
            else -> Link.BLOCK
        }
    }
}
