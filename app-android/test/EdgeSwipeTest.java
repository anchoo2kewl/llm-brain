import app.llmbrain.hub.mobile.EdgeSwipe;

/** The left edge swipe. The iPhone app's tests use the same distances. Run app-android/test.sh. */
public final class EdgeSwipeTest {
    private static int failures = 0;

    private static void expect(boolean ok, String what) {
        if (!ok) {
            failures++;
            System.out.println("FAIL: " + what);
        }
    }

    /** One finger from (x, y) to (x + dx, y + dy) in five steps. True when it goes back. */
    private static boolean swipe(float x, float y, float dx, float dy) {
        EdgeSwipe swipe = new EdgeSwipe();
        swipe.down(x, y);
        for (int i = 1; i <= 5; i++) {
            swipe.move(x + dx * i / 5, y + dy * i / 5);
        }
        return swipe.up(x + dx, y + dy);
    }

    public static void main(String[] args) {
        expect(swipe(10, 300, 80, 10), "a swipe from the edge goes back");
        expect(!swipe(40, 300, 80, 10), "a swipe that starts on the page stays with the page");
        expect(!swipe(10, 300, 40, 0), "a short swipe stays");
        expect(!swipe(10, 300, 10, 200), "a scroll that starts at the edge stays with the page");
        expect(!swipe(10, 300, 80, 50), "a swipe that goes up or down stays");

        EdgeSwipe tap = new EdgeSwipe();
        tap.down(5, 300);
        expect(!tap.move(8, 302), "a tap at the edge stays with the page");
        expect(!tap.up(8, 302), "a tap does not go back");

        EdgeSwipe stopped = new EdgeSwipe();
        stopped.down(5, 300);
        expect(stopped.move(40, 300), "the app takes a clear swipe");
        stopped.otherFinger();
        expect(stopped.taken(), "the app keeps a swipe that gets a second finger");
        expect(!stopped.up(100, 300), "a swipe with a second finger does not go back");
        expect(!stopped.taken(), "the swipe ends when the last finger leaves");

        EdgeSwipe system = new EdgeSwipe();
        system.down(5, 300);
        system.move(40, 300);
        system.cancel();
        expect(!system.up(100, 300), "a swipe that the system took does not go back");

        expect(EdgeSwipe.goesBack(80, 10) && !EdgeSwipe.goesBack(-80, 0), "the distance rule");
        // The back rule: a session (Reader or terminal) -> the session list -> the hub list.
        expect(EdgeSwipe.step(true, false, false, false) == EdgeSwipe.Step.SESSION_LIST, "a terminal page goes to the session list");
        expect(EdgeSwipe.step(true, false, true, false) == EdgeSwipe.Step.SESSION_LIST, "a Reader on a terminal page too");
        expect(EdgeSwipe.step(true, true, true, false) == EdgeSwipe.Step.CLOSE_READER, "a Reader on the workspace shows its list");
        expect(EdgeSwipe.step(true, true, false, false) == EdgeSwipe.Step.HUB_LIST, "the session list goes to the hub list");
        expect(EdgeSwipe.step(false, false, false, false) == EdgeSwipe.Step.HUB_LIST, "no page yet: the hub list");
        expect(EdgeSwipe.step(true, false, false, true) == EdgeSwipe.Step.HUB_LIST,
                "the session list did not come (failed or went elsewhere): back leaves the hub, no loop");
        expect(EdgeSwipe.step(true, true, true, true) == EdgeSwipe.Step.CLOSE_READER, "the list came: as usual");
        float[] strip = EdgeSwipe.strip(800);
        expect(strip[0] == 300 && strip[1] == 500, "the taken strip is 200 dp in the middle");
        float[] small = EdgeSwipe.strip(120);
        expect(small[0] == 0 && small[1] == 120, "a short page: all of it");
        expect(EdgeSwipe.strip(-5)[1] == 0, "no page height: no strip");

        if (failures > 0) {
            System.exit(1);
        }
        System.out.println("app-android edge swipe tests: ok");
    }
}
