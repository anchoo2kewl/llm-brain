package app.llmbrain.hub.mobile;

/**
 * A swipe from the left screen edge, also on the terminal. The numbers are the same as the iPhone app's
 * (PhonePage.swipeGoesBack). All values are in dp. A swipe that does not start at the edge stays with the page.
 */
public final class EdgeSwipe {
    public static final float EDGE = 24;
    /** The move after which the swipe belongs to the app and the page gets a cancel. */
    public static final float TAKE = 16;
    public static final float BACK = 60;

    private boolean tracking;
    private boolean taken;
    private boolean dropped;
    private float startX;
    private float startY;

    /** A first finger at {@code x}, {@code y}. */
    public void down(float x, float y) {
        cancel();
        tracking = x <= EDGE;
        startX = x;
        startY = y;
    }

    /** True once the swipe belongs to the app: from then on the page must not see the touch. */
    public boolean move(float x, float y) {
        if (tracking && !taken) {
            float dx = x - startX;
            float dy = Math.abs(y - startY);
            if (dy > TAKE && dy >= dx) {
                tracking = false; // a scroll that starts near the edge
            } else if (dx >= TAKE && dx > 2 * dy) {
                taken = true;
            }
        }
        return taken;
    }

    /** True while the app has the touch, until the last finger leaves. */
    public boolean taken() {
        return taken;
    }

    /** A second finger. A taken swipe stays with the app but does not go back. */
    public void otherFinger() {
        tracking = false;
        dropped = taken;
    }

    /** The last finger left the screen. True when the swipe goes back. */
    public boolean up(float x, float y) {
        boolean back = taken && !dropped && goesBack(x - startX, y - startY);
        cancel();
        return back;
    }

    /** The system took the touch, or no hub page is open. */
    public void cancel() {
        tracking = false;
        taken = false;
        dropped = false;
    }

    public static boolean goesBack(float dx, float dy) {
        return dx >= BACK && dx > 2 * Math.abs(dy);
    }

    /** Where back goes. The same rule as the iPhone app (PhonePage.back). */
    public enum Step { CLOSE_READER, SESSION_LIST, HUB_LIST }

    /**
     * A session (Reader or terminal) goes to the session list, the session list to the hub list. On the workspace the
     * session list is the page itself, under the Reader. Any other hub page goes to the session list too.
     * {@code listAsked}: back asked for the session list, and it did not come (the page failed or went elsewhere):
     * this back leaves the hub, so back can never loop.
     */
    public static Step step(boolean hubOpen, boolean onWorkspace, boolean readerOpen, boolean listAsked) {
        if (!hubOpen || (onWorkspace && !readerOpen) || (listAsked && !onWorkspace)) {
            return Step.HUB_LIST;
        }
        return onWorkspace ? Step.CLOSE_READER : Step.SESSION_LIST;
    }

    /** Android's limit for the part of an edge that the app takes from the system's back gesture. */
    public static final float EXCLUDED = 200;

    /** The taken strip, {top, bottom} in dp from the top of a page {@code height} dp tall: in its middle. */
    public static float[] strip(float height) {
        float size = Math.min(EXCLUDED, Math.max(0, height));
        float top = (Math.max(0, height) - size) / 2;
        return new float[] {top, top + size};
    }
}
