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
        expect(Outbox.enter(true, null, false) == Outbox.Enter.SEND, "software Send")
        expect(Outbox.enter(false, null, false) == Outbox.Enter.DEFAULT, "other software action")
        expect(Outbox.enter(true, true, true) == Outbox.Enter.DEFAULT, "Shift and Return")
        expect(Outbox.enter(false, false, true) == Outbox.Enter.SEND, "hardware Return")
        expect(Outbox.enter(true, false, false) == Outbox.Enter.IGNORE, "key up or repeat")
        val pending = Outbox.Box()
        expect(Outbox.hasUnsent(" ", null) && !Outbox.hasUnsent("", null), "keep even a space in a draft")
        val send = pending.add("hi", 1, 0)
        expect(Outbox.hasUnsent("", pending), "keep a pending send visible")
        Outbox.ended(send, "offline", 1)
        expect(Outbox.hasUnsent(null, pending), "keep Retry and Edit after a failure")
        Outbox.retry(pending, send, 2)
        Outbox.ended(send, null, 3)
        expect(!Outbox.hasUnsent("", pending), "allow Text after the Hub accepts the retry")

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
        expect(Outbox.mark(b, 1000).startsWith("✕ Not sent. No route.") && Outbox.mark(b, 1000).endsWith("retry or edit."), "failed")
        expect(Outbox.retry(box, b, 2000) && b.state == Outbox.State.SENDING && b.problem == null, "retry sends again")
        expect(!Outbox.retry(box, a, 2000), "only a failed bubble retries")
        expect(Outbox.mark(b, 0) == "◷ Sending…", "the retried one sends")

        // The match: only user rows after the send, same text with other spaces, each row ends one bubble.
        Outbox.match(box, listOf(user(9, "run the tests"), ReaderFeed.Item(11, "assistant", "run the tests")))
        expect(box.locals.size == 2 && box.seen.isEmpty(), "an older row or an answer is not the sent text")
        Outbox.match(box, listOf(user(12, "  run the tests\r\n")))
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

        // Other spaces inside are another text: a later send must not end an earlier failed one.
        val spaces = Outbox.Box()
        val unsent = spaces.add("a  b", 5, 0)
        Outbox.ended(unsent, "Not sent.", 0)
        val went = spaces.add("a b", 5, 0)
        Outbox.match(spaces, listOf(user(6, "a b")))
        expect(spaces.locals == listOf(unsent), "the failed 'a  b' stays, 'a b' is in the transcript")
        expect(spaces.locals.none { it === went }, "the sent one went")

        // A failed "ok", then an "ok" that went: the row is the second one's.
        val retyped = Outbox.Box()
        val failedOk = retyped.add("ok", 10, 0)
        Outbox.ended(failedOk, "No route.", 0)
        val wentOk = retyped.add("ok", 10, 0)
        Outbox.ended(wentOk, null, 0)
        Outbox.match(retyped, listOf(user(11, "ok")))
        expect(retyped.locals == listOf(failedOk), "the row ends the text that went, the failed one stays")

        // Retry from a menu opened before the transcript showed the text: no second send.
        val shown = Outbox.Box()
        val late = shown.add("go on", 5, 0)
        Outbox.ended(late, "No answer from the hub.", 0)
        Outbox.match(shown, listOf(user(6, "go on")))
        expect(!Outbox.retry(shown, late, 0), "a text the transcript took does not retry")

        // Edit: a failed text goes back in the input box.
        val edits = Outbox.Box()
        val long = edits.add("too long", 5, 0)
        val busy = edits.add("busy", 5, 0)
        expect(Outbox.edit(edits, busy, "") == null && edits.locals.size == 2, "only a failed bubble can edit")
        Outbox.ended(long, "Too long.", 0)
        expect(Outbox.edit(edits, long, "draft") == "draft\ntoo long" && edits.locals == listOf(busy), "edit after the draft")
        Outbox.ended(busy, "No route.", 0)
        expect(Outbox.edit(edits, busy, "") == "busy" && edits.locals.isEmpty(), "edit into an empty box")

        val again = Outbox.Box()
        again.add("ok", 5, 0)
        again.add("ok", 5, 0)
        Outbox.match(again, listOf(user(6, "ok")))
        Outbox.match(again, listOf(user(6, "ok"))) // a Reader opened again gets the same row again
        expect(again.locals.size == 1 && again.seen == setOf(6L), "one row ends one bubble, also when it comes again")

        val cleared = Outbox.Box()
        cleared.transcript(70)
        cleared.add("hello", 500, 0)
        cleared.seen.add(3)
        Outbox.match(cleared, listOf(user(4, "hello")))
        expect(cleared.locals.size == 1, "an id from before the send is not it")
        cleared.transcript(70)
        cleared.transcript(0)
        expect(cleared.locals[0].after == 500L, "the same transcript, or none found, keeps the ids")
        cleared.transcript(71) // a /clear, also one while the Reader was closed
        expect(cleared.seen.isEmpty(), "old two-tick ids do not mark rows of the new transcript")
        Outbox.match(cleared, listOf(user(4, "hello")))
        expect(cleared.locals.isEmpty() && cleared.seen == setOf(4L), "after a /clear the new ids count")

        val lost = Outbox.Box()
        Outbox.ended(lost.add("first", 1, 0), "Not sent.", 0)
        Outbox.ended(lost.add("went", 1, 0), null, 0)
        lost.add("going", 1, 0)
        expect(Outbox.saved("typing", lost, 100) == "typing\nfirst\ngoing", "a saved draft keeps failed and sending texts")
        expect(Outbox.saved(null, lost, 100) == "first\ngoing" && Outbox.saved("", null, 100) == "", "a saved draft without a box")
        val big = Outbox.Box()
        Outbox.ended(big.add("x".repeat(50), 5, 0), "Too long.", 0)
        expect(Outbox.saved("a", big, 20) == "a", "a text past the room is left out, the draft that fits stays")
        expect(Outbox.saved("y".repeat(30), big, 20) == "", "nothing fits")

        if (failures > 0) {
            System.exit(1)
        }
        println("app-android outbox tests: ok")
    }
}
