package app.llmbrain.hub.mobile

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * A swipe from the left screen edge, also on the terminal. The numbers are the same as the iPhone app's
 * (PhonePage.swipeGoesBack). All values are in dp. A swipe that does not start at the edge stays with the page.
 */
class EdgeSwipe {
    private var tracking = false
    private var taken = false
    private var dropped = false
    private var startX = 0f
    private var startY = 0f

    /** A first finger at `x`, `y`. */
    fun down(x: Float, y: Float) {
        cancel()
        tracking = x <= EDGE
        startX = x
        startY = y
    }

    /** True once the swipe belongs to the app: from then on the page must not see the touch. */
    fun move(x: Float, y: Float): Boolean {
        if (tracking && !taken) {
            val dx = x - startX
            val dy = abs(y - startY)
            if (dy > TAKE && dy >= dx) {
                tracking = false // a scroll that starts near the edge
            } else if (dx >= TAKE && dx > 2 * dy) {
                taken = true
            }
        }
        return taken
    }

    /** True while the app has the touch, until the last finger leaves. */
    fun taken(): Boolean {
        return taken
    }

    /** A second finger. A taken swipe stays with the app but does not go back. */
    fun otherFinger() {
        tracking = false
        dropped = taken
    }

    /** The last finger left the screen. True when the swipe goes back. */
    fun up(x: Float, y: Float): Boolean {
        val back = taken && !dropped && goesBack(x - startX, y - startY)
        cancel()
        return back
    }

    /** The system took the touch, or no hub page is open. */
    fun cancel() {
        tracking = false
        taken = false
        dropped = false
    }

    /** Where back goes. The same rule as the iPhone app (PhonePage.back). */
    enum class Step { CLOSE_READER, SESSION_LIST, HUB_LIST }

    companion object {
        const val EDGE = 24f

        /** The move after which the swipe belongs to the app and the page gets a cancel. */
        const val TAKE = 16f
        const val BACK = 60f

        /** Android's limit for the part of an edge that the app takes from the system's back gesture. */
        const val EXCLUDED = 200f

        fun goesBack(dx: Float, dy: Float): Boolean {
            return dx >= BACK && dx > 2 * abs(dy)
        }

        /**
         * A session (Reader or terminal) goes to the session list, the session list to the hub list. On the
         * workspace the session list is the page itself, under the Reader. Any other hub page goes to the session
         * list too. `listAsked`: back asked for the session list, and it did not come (the page failed or went
         * elsewhere): this back leaves the hub, so back can never loop.
         */
        fun step(hubOpen: Boolean, onWorkspace: Boolean, readerOpen: Boolean, listAsked: Boolean): Step {
            if (!hubOpen || (onWorkspace && !readerOpen) || (listAsked && !onWorkspace)) {
                return Step.HUB_LIST
            }
            return if (onWorkspace) Step.CLOSE_READER else Step.SESSION_LIST
        }

        /** The taken strip, {top, bottom} in dp from the top of a page `height` dp tall: in its middle. */
        fun strip(height: Float): FloatArray {
            val size = min(EXCLUDED, max(0f, height))
            val top = (max(0f, height) - size) / 2
            return floatArrayOf(top, top + size)
        }
    }
}
