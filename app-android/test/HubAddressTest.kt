import app.llmbrain.hub.mobile.HubAddress
import app.llmbrain.hub.mobile.HubAddress.Answer
import app.llmbrain.hub.mobile.HubAddress.Link

/** The same cases as the AllowList tests in app-mac and the link tests in app-ios. Run app-android/test.sh. */
object HubAddressTest {
    private var failures = 0

    private fun expect(ok: Boolean, what: String) {
        if (!ok) {
            failures++
            println("FAIL: $what")
        }
    }

    private const val ONE = "http://100.64.0.1:8787"
    private const val TWO = "http://100.64.0.2:8787"
    private const val THREE = "https://hub.tail1234.ts.net"

    private fun refusesList(typed: String): Boolean {
        return try {
            HubAddress.parseList(typed)
            false
        } catch (e: IllegalArgumentException) {
            true
        }
    }

    private fun hubLists() {
        expect(HubAddress.parseList("$ONE, $THREE\n$ONE/") == listOf(ONE, THREE), "several addresses, no copies")
        expect(refusesList("$ONE http://192.168.1.5"), "one refused address refuses the entry")
        expect(refusesList("  "), "an empty entry")
        var saved = HubAddress.adding(listOf(ONE), HubAddress.decodeHubs(""))
        saved = HubAddress.adding(listOf(TWO), saved)
        saved = HubAddress.adding(listOf(ONE, THREE), saved)
        expect(saved == listOf(listOf(ONE, THREE), listOf(TWO)), "newest first; a hub replaces one that shares an address")
        expect(HubAddress.decodeHubs(HubAddress.encodeHubs(saved)) == saved, "save and load")
        expect(
            HubAddress.decodeHubs("$ONE\n$TWO") == listOf(listOf(ONE), listOf(TWO)),
            "a list saved by the first version still loads",
        )
        expect(
            HubAddress.decodeHubs("http://example.com\nnot a url\n$ONE http://192.168.1.5\n") == listOf(listOf(ONE)),
            "a saved address must still pass the allow list",
        )
    }

    private fun presets() {
        val saved = listOf(listOf(THREE), listOf("http://100.64.0.9:8787"))
        expect(
            HubAddress.preset("$ONE/ $THREE\r\n\n$TWO\r\n", saved) ==
                listOf(listOf(ONE, THREE), listOf(TWO), listOf("http://100.64.0.9:8787")),
            "preset hubs go first and replace saved ones that share an address",
        )
        expect(HubAddress.preset("http://192.168.1.5\n", saved) == null, "a preset must pass the allow list")
    }

    private fun chosen(answers: List<Answer>, expected: String?, current: String?): String {
        val got = HubAddress.choose(answers, ONE, expected, current)
        return got?.address ?: ""
    }

    private fun routes() {
        val slow = Answer(ONE, "studio", 500)
        val fast = Answer(THREE, "studio", 100)
        val impostor = Answer(TWO, "laptop", 10)
        expect(chosen(listOf(slow, fast, impostor), null, null) == THREE, "fastest of the same hub")
        expect(
            chosen(listOf(fast, impostor), null, null) == TWO,
            "with no node known and the first address down, the fastest decides, as on the Mac",
        )
        expect(chosen(listOf(slow, fast), "studio", ONE) == ONE, "keep an address that answers")
        expect(chosen(listOf(fast, impostor), "studio", ONE) == THREE, "move when it fails")
        expect(chosen(listOf(impostor), "studio", ONE).isEmpty(), "never another hub")
        expect(chosen(listOf(impostor), "studio", TWO).isEmpty(), "not even when it is in use")
        expect(
            chosen(listOf(slow, impostor), null, TWO) == ONE,
            "with no node known, the first address decides, also against the one in use",
        )
        expect(chosen(emptyList(), null, null).isEmpty(), "no answer")
        expect(
            HubAddress.moved("$ONE/terminals/3?q=a%20b#end", ONE, THREE) == "$THREE/terminals/3?q=a%20b#end",
            "same page on the new address",
        )
        expect(HubAddress.moved(null, ONE, THREE) == THREE + HubAddress.START, "no page yet")
        expect(HubAddress.moved("about:blank", ONE, THREE) == THREE + HubAddress.START, "blank page")
        expect(HubAddress.moved(ONE, ONE, THREE) == "$THREE/", "no path")
        expect(HubAddress.moved("https://evil.example/x", ONE, THREE) == THREE + HubAddress.START, "an outside page")
    }

    @JvmStatic
    fun main(args: Array<String>) {
        val allowed = arrayOf(
            arrayOf("http://127.0.0.1:8787", "http://127.0.0.1:8787"),
            arrayOf("http://127.0.0.1:8787/some/path?x=1#f", "http://127.0.0.1:8787"),
            arrayOf("https://hub.tail1234.ts.net", "https://hub.tail1234.ts.net"),
            arrayOf("https://hub.tail1234.ts.net:443/", "https://hub.tail1234.ts.net"),
            arrayOf("http://Mac.Tail1234.TS.NET:8787/", "http://mac.tail1234.ts.net:8787"),
            arrayOf("http://100.64.0.1:8787", "http://100.64.0.1:8787"),
            arrayOf("http://100.127.255.254:8787", "http://100.127.255.254:8787"),
            arrayOf("http://[::1]:8787", "http://[::1]:8787"),
            arrayOf("http://[fd7a:115c:a1e0::1]:8787", "http://[fd7a:115c:a1e0::1]:8787"),
            arrayOf("http://[0:0:0:0:0:0:0:1]:8787", "http://[::1]:8787"),
            arrayOf("http://[FD7A:115C:A1E0:0::1]:8787", "http://[fd7a:115c:a1e0::1]:8787"),
            // The longest run of zero groups is the one that becomes "::".
            arrayOf("http://[fd7a:115c:a1e0:0:1:0:0:1]", "http://[fd7a:115c:a1e0:0:1::1]"),
        )
        for (c in allowed) {
            try {
                val got = HubAddress.validate(c[0])
                expect(got == c[1], c[0] + " gave " + got)
            } catch (e: IllegalArgumentException) {
                expect(false, c[0] + " was refused: " + e.message)
            }
        }
        val refused = arrayOf(
            "http://example.com", "http://192.168.1.10:8787", "http://10.0.0.5", "http://100.63.255.255",
            "http://100.128.0.1", "http://127.0.0.1.evil.com", "http://evil.com/.ts.net", "http://evilts.net",
            "http://ts.net", "http://.ts.net", "http://foo.ts.net.evil.com", "http://localhost:8787",
            "http://[2001:db8::1]", "http://user:pw@127.0.0.1:8787", "http://127.0.0.1@evil.com",
            "ftp://127.0.0.1", "file:///etc/passwd", "127.0.0.1:8787", "http://100.64.0.1:70000",
            "http://100.64.0.1\\@evil.com", "",
            "http://100.064.0.1", "http://100.077.0.1", "http://127.010.0.1", "http://0127.0.0.1",
        )
        for (bad in refused) {
            try {
                expect(false, bad + " was allowed as " + HubAddress.validate(bad))
            } catch (e: IllegalArgumentException) {
                // refused, as it must be
            }
        }
        val hub = "http://100.64.0.1:8787"
        val links = arrayOf(
            "http://100.64.0.1:8787/" to Link.INSIDE,
            "http://100.64.0.1:8787/search?q=a|b {c}" to Link.INSIDE,
            "about:blank" to Link.INSIDE,
            "http://100.64.0.1:8788/" to Link.EXTERNAL,
            "https://100.64.0.1:8787/" to Link.EXTERNAL,
            "http://100.64.0.2:8787/" to Link.EXTERNAL,
            "https://github.com/anchoo2kewl/llm-brain" to Link.EXTERNAL,
            "http://100.64.0.1:8787@evil.example/" to Link.EXTERNAL,
            "mailto:someone@example.com" to Link.EXTERNAL,
            "file:///etc/passwd" to Link.BLOCK,
            "javascript:alert(1)" to Link.BLOCK,
            "data:text/html,x" to Link.BLOCK,
            "intent://scan#Intent;end" to Link.BLOCK,
        )
        for ((url, want) in links) {
            val got = HubAddress.decide(url, hub)
            expect(got == want, "$url should be $want, was $got")
        }
        expect(HubAddress.blocksPage("https://evil.example/post", hub, true), "an outside page from a POST form")
        expect(!HubAddress.blocksPage("$hub/chats/new", hub, true), "a hub page")
        expect(!HubAddress.blocksPage("about:blank", hub, true), "a blank page")
        expect(!HubAddress.blocksPage("https://evil.example/pixel", hub, false), "only full pages are checked here")
        hubLists()
        presets()
        routes()
        if (failures > 0) {
            System.exit(1)
        }
        println("app-android tests: ok")
    }
}
