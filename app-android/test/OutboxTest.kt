package app.llmbrain.hub.mobile

/** The Reader's local bubbles: states, marks and the match with the transcript. Run app-android/test.sh. */
object OutboxTest {
    private var failures = 0

    private fun expect(ok: Boolean, what: String) {
        if (!ok) {
            failures++
            println("FAIL: $what")
        }
    }

    private fun user(id: Long, text: String): ReaderFeed.Item {
        return ReaderFeed.Item(id, "user", text)
    }

    @JvmStatic
    fun main(args: Array<String>) {
        val box = Outbox.Box()
        val a = box.add("run the tests", 10, 0)
        val b = box.add("yes", 10, 0)
        expect(a.id < 0 && b.id < 0 && a.id != b.id, "local ids are negative and differ")
        expect(Outbox.mark(a, 0) == "◷ Sending…", "a new bubble is sending")

        Outbox.ended(a, null, 1000)
        expect(a.state == Outbox.State.ACCEPTED && Outbox.mark(a, 2000) == "✓ Sent", "the hub took it: one tick")
        expect(
            Outbox.mark(a, 1000 + Outbox.QUEUED_MILLIS).startsWith("✓ Queued"),
            "not in the transcript after a minute: queued",
        )
        Outbox.ended(b, "Not sent. No route.", 1000)
        expect(Outbox.mark(b, 1000).startsWith("✕ Not sent. No route.") && Outbox.mark(b, 1000).endsWith("retry."), "failed")
        expect(Outbox.retry(b, 2000) && b.state == Outbox.State.SENDING && b.problem == null, "retry sends again")
        expect(!Outbox.retry(a, 2000), "only a failed bubble retries")

        // The match: only user rows after the send, same text with other spaces, each row ends one bubble.
        Outbox.match(box, listOf(user(9, "run the tests"), ReaderFeed.Item(11, "assistant", "run the tests")))
        expect(box.locals.size == 2 && box.seen.isEmpty(), "an older row or an answer is not the sent text")
        Outbox.match(box, listOf(user(12, "  run the\n tests ")))
        expect(box.locals.size == 1 && box.locals[0] === b && box.seen == setOf(12L), "the transcript row replaces it")
        Outbox.match(box, listOf(user(13, "run the tests")))
        expect(box.locals.size == 1 && box.seen == setOf(12L), "a second same row has no bubble left")

        val twice = Outbox.Box()
        val first = twice.add("ok", 5, 0)
        twice.add("ok", 5, 0)
        Outbox.match(twice, listOf(user(6, "ok")))
        expect(twice.locals.size == 1 && twice.locals[0] !== first, "the oldest same text goes first")

        val failed = Outbox.Box()
        Outbox.ended(failed.add("go", 5, 0), "No answer from the hub.", 0)
        Outbox.match(failed, listOf(user(6, "go")))
        expect(failed.locals.isEmpty(), "a failed send that the transcript shows did go")

        val cleared = Outbox.Box()
        cleared.add("hello", 500, 0)
        cleared.seen.add(400)
        Outbox.match(cleared, listOf(user(3, "hello")))
        expect(cleared.locals.size == 1, "an id from before the send is not it")
        cleared.newTranscript()
        Outbox.match(cleared, listOf(user(3, "hello")))
        expect(cleared.locals.isEmpty() && cleared.seen == setOf(3L), "after a /clear the new ids count")

        if (failures > 0) {
            System.exit(1)
        }
        println("app-android outbox tests: ok")
    }
}
