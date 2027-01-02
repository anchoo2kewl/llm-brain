package app.llmbrain.hub.mobile

/**
 * What the Reader sent and the transcript does not show yet, as local bubbles with a mark:
 * sending, the hub took it (one tick), in the transcript (two ticks), or failed (Retry).
 * Pure rules, no Android: test/OutboxTest.kt. The activity keeps one Box per hub and terminal, on the main thread.
 */
internal object Outbox {
    enum class State { SENDING, ACCEPTED, FAILED }

    /** After this, a text the hub took but the transcript does not show gets the "Queued" note. */
    const val QUEUED_MILLIS = 60_000L

    /**
     * `id`: negative, so it never meets a message id in the list. `after`: the Reader's last message id at the
     * send; only a later row can be this text.
     */
    class Local(val id: Long, val text: String, var after: Long, var at: Long) {
        var state = State.SENDING
        var problem: String? = null
    }

    enum class Enter { SEND, IGNORE, DEFAULT }

    /** A software action has no key event. Hardware Return sends only on the first press. */
    fun enter(sendAction: Boolean, shift: Boolean?, firstPress: Boolean): Enter = when {
        shift == null -> if (sendAction) Enter.SEND else Enter.DEFAULT
        shift -> Enter.DEFAULT
        firstPress -> Enter.SEND
        else -> Enter.IGNORE
    }

    fun hasUnsent(draft: String?, box: Box?): Boolean =
        !draft.isNullOrEmpty() || box?.locals?.any { it.state != State.ACCEPTED } == true

    class Box {
        val locals = ArrayList<Local>()

        /** Transcript rows that a local bubble became: they show two ticks, and end no other bubble. */
        val seen = HashSet<Long>()
        private var next = -1L

        /** The transcript the ids belong to; it outlives one Reader, so a /clear while it is closed counts. */
        private var session = 0L

        fun add(text: String, after: Long, now: Long): Local {
            val local = Local(next--, text, after, now)
            locals.add(local)
            return local
        }

        fun find(id: Long): Local? {
            return locals.firstOrNull { it.id == id }
        }

        /** The Reader found the terminal's transcript. Another one (a /clear) starts its ids again. */
        fun transcript(found: Long) {
            if (found == 0L) {
                return
            }
            if (session != 0L && session != found) {
                for (local in locals) {
                    local.after = 0 // any row of the new transcript is later
                }
                seen.clear()
            }
            session = found
        }
    }

    /**
     * The same text: exact, but for the ends and the line ends, which the CLI can change. Not the spaces inside,
     * so a later sent text does not end an earlier failed one with other spaces (its text would be lost).
     */
    fun same(a: String, b: String): Boolean {
        return norm(a) == norm(b)
    }

    private fun norm(text: String): String {
        return text.replace(Regex("\r\n?"), "\n").trim()
    }

    /**
     * The new transcript rows take the place of their local bubbles. Each user row ends at most one bubble, the
     * oldest with the same text that was sent before the row, first of those that went. Also a failed one: "no
     * answer" can mean it went.
     */
    fun match(box: Box, rows: List<ReaderFeed.Item>) {
        for (row in rows) {
            if (row.kind != "user" || box.seen.contains(row.id)) {
                continue // a page that comes again (a Reader opened again) must not end a second bubble
            }
            // A text that went comes first: a failed one with the same text must not take its row.
            val local = box.locals.firstOrNull { it.state != State.FAILED && row.id > it.after && same(it.text, row.text) }
                ?: box.locals.firstOrNull { row.id > it.after && same(it.text, row.text) } ?: continue
            box.locals.remove(local)
            box.seen.add(row.id)
        }
    }

    /** The mark under a bubble. */
    fun mark(local: Local, now: Long): String {
        return when (local.state) {
            State.SENDING -> "◷ Sending…"
            State.ACCEPTED ->
                if (now - local.at >= QUEUED_MILLIS) "✓ Queued: the agent reads it after its current step" else "✓ Sent"
            State.FAILED -> "✕ " + (local.problem ?: "Not sent.") + " Tap to retry or edit."
        }
    }

    /**
     * The draft to save when Android can end the app: the input box's text, then each failed or still sending
     * text, so no text is lost. A sending text can have gone: it comes back only as a draft, never sent again by
     * itself. Texts the hub took are not kept: they went. At most `room` characters.
     */
    fun saved(draft: String?, box: Box?, room: Int): String {
        val parts = ArrayList<String>()
        if (!draft.isNullOrEmpty()) {
            parts.add(draft)
        }
        box?.locals?.filter { it.state != State.ACCEPTED }?.forEach { parts.add(it.text) }
        val out = StringBuilder()
        for (part in parts) {
            val more = if (out.isEmpty()) part.length else part.length + 1
            if (out.length + more <= room) { // a part that does not fit is left out, not the ones that fit
                if (out.isNotEmpty()) {
                    out.append('\n')
                }
                out.append(part)
            }
        }
        return out.toString()
    }

    /** A send ended: the hub took it (`problem` null), or not. The queued clock starts when the hub took it. */
    fun ended(local: Local, problem: String?, now: Long) {
        local.state = if (problem == null) State.ACCEPTED else State.FAILED
        local.problem = problem
        local.at = now
    }

    /**
     * Edit a failed bubble: it goes, and its text goes back in the input box after `draft`. The draft to show.
     * A text that every retry fails (too long) can then change. Null for any other state.
     */
    fun edit(box: Box, local: Local, draft: String): String? {
        if (local.state != State.FAILED || !box.locals.remove(local)) {
            return null
        }
        return if (draft.isEmpty()) local.text else draft + "\n" + local.text
    }

    /** Retry a failed bubble: it is sending again. False for any other state, or when the transcript took it. */
    fun retry(box: Box, local: Local, now: Long): Boolean {
        if (local.state != State.FAILED || !box.locals.contains(local)) {
            return false
        }
        local.state = State.SENDING
        local.problem = null
        local.at = now
        return true
    }
}
