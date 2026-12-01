import app.llmbrain.hub.mobile.EdgeSwipe

/** The left edge swipe. The iPhone app's tests use the same distances. Run app-android/test.sh. */
object EdgeSwipeTest {
    private var failures = 0

    private fun expect(ok: Boolean, what: String) {
        if (!ok) {
            failures++
            println("FAIL: $what")
        }
    }

    /** One finger from (x, y) to (x + dx, y + dy) in five steps. True when it goes back. */
    private fun swipe(x: Float, y: Float, dx: Float, dy: Float): Boolean {
        val swipe = EdgeSwipe()
        swipe.down(x, y)
        for (i in 1..5) {
            swipe.move(x + dx * i / 5, y + dy * i / 5)
        }
        return swipe.up(x + dx, y + dy)
    }

    @JvmStatic
    fun main(args: Array<String>) {
        expect(swipe(10f, 300f, 80f, 10f), "a swipe from the edge goes back")
        expect(!swipe(40f, 300f, 80f, 10f), "a swipe that starts on the page stays with the page")
        expect(!swipe(10f, 300f, 40f, 0f), "a short swipe stays")
        expect(!swipe(10f, 300f, 10f, 200f), "a scroll that starts at the edge stays with the page")
        expect(!swipe(10f, 300f, 80f, 50f), "a swipe that goes up or down stays")

        val tap = EdgeSwipe()
        tap.down(5f, 300f)
        expect(!tap.move(8f, 302f), "a tap at the edge stays with the page")
        expect(!tap.up(8f, 302f), "a tap does not go back")

        val stopped = EdgeSwipe()
        stopped.down(5f, 300f)
        expect(stopped.move(40f, 300f), "the app takes a clear swipe")
        stopped.otherFinger()
        expect(stopped.taken(), "the app keeps a swipe that gets a second finger")
        expect(!stopped.up(100f, 300f), "a swipe with a second finger does not go back")
        expect(!stopped.taken(), "the swipe ends when the last finger leaves")

        val system = EdgeSwipe()
        system.down(5f, 300f)
        system.move(40f, 300f)
        system.cancel()
        expect(!system.up(100f, 300f), "a swipe that the system took does not go back")

        expect(EdgeSwipe.goesBack(80f, 10f) && !EdgeSwipe.goesBack(-80f, 0f), "the distance rule")
        // The back rule: a session (Reader or terminal) -> the session list -> the hub list.
        expect(EdgeSwipe.step(true, false, false, false) == EdgeSwipe.Step.SESSION_LIST, "a terminal page goes to the session list")
        expect(EdgeSwipe.step(true, false, true, false) == EdgeSwipe.Step.SESSION_LIST, "a Reader on a terminal page too")
        expect(EdgeSwipe.step(true, true, true, false) == EdgeSwipe.Step.CLOSE_READER, "a Reader on the workspace shows its list")
        expect(EdgeSwipe.step(true, true, false, false) == EdgeSwipe.Step.HUB_LIST, "the session list goes to the hub list")
        expect(EdgeSwipe.step(false, false, false, false) == EdgeSwipe.Step.HUB_LIST, "no page yet: the hub list")
        expect(
            EdgeSwipe.step(true, false, false, true) == EdgeSwipe.Step.HUB_LIST,
            "the session list did not come (failed or went elsewhere): back leaves the hub, no loop",
        )
        expect(EdgeSwipe.step(true, true, true, true) == EdgeSwipe.Step.CLOSE_READER, "the list came: as usual")
        val strip = EdgeSwipe.strip(800f)
        expect(strip[0] == 300f && strip[1] == 500f, "the taken strip is 200 dp in the middle")
        val small = EdgeSwipe.strip(120f)
        expect(small[0] == 0f && small[1] == 120f, "a short page: all of it")
        expect(EdgeSwipe.strip(-5f)[1] == 0f, "no page height: no strip")

        if (failures > 0) {
            System.exit(1)
        }
        println("app-android edge swipe tests: ok")
    }
}
