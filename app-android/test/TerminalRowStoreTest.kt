package app.llmbrain.hub.mobile

/** The row cache's keys and when they go: TerminalRowStore. Run app-android/test.sh. */
object TerminalRowStoreTest {
    private var failures = 0

    private fun expect(ok: Boolean, what: String) {
        if (!ok) {
            failures++
            println("FAIL: $what")
        }
    }

    /** Fill the store's row: text, one style for each of 4 columns, and the cursor column. */
    private fun row(store: TerminalRowStore<String>, text: String, style: Long = 0, cursor: Int = -1) {
        val chars = (text + "zzzz").toCharArray() // the line buffer is longer than its text, as Termux's is
        store.setText(chars, text.length)
        store.styles(4).fill(style)
        store.extra.fill(0)
        store.extra[2] = cursor
    }

    @JvmStatic
    fun main(args: Array<String>) {
        val freed = ArrayList<String>()
        val store = TerminalRowStore<String> { freed.add(it) }
        val owner = Any()
        val palette = intArrayOf(1, 2, 3)
        store.begin(owner, 100, palette, 3)

        row(store, "abc")
        expect(store.find() == null, "a new row: miss")
        store.put("abc")
        row(store, "abc")
        expect(store.find() == "abc", "the same row again: hit")
        row(store, "ab")
        expect(store.find() == null, "a shorter text: miss, though the buffer still holds the old char")
        row(store, "abc", style = 7)
        expect(store.find() == null, "another style: miss")
        row(store, "abc", cursor = 1)
        expect(store.find() == null, "the cursor on the row: miss")

        // The text buffer grows only when it is too small.
        row(store, "abcdef")
        val buffer = store.text
        row(store, "a")
        expect(store.text === buffer && store.textUsed == 1, "a shorter row keeps the buffer")

        // A put for the same key replaces without free: a frame can have drawn the old value already.
        row(store, "abc")
        store.find()
        store.put("abc again")
        expect(freed.isEmpty(), "a replaced row is not freed")
        row(store, "abc")
        expect(store.find() == "abc again", "the new value")

        // Least recently used goes first, and is freed.
        row(store, "one")
        store.find()
        store.put("one")
        row(store, "abc")
        store.find() // used: "one" is now the eldest
        row(store, "two")
        store.find()
        store.put("two")
        row(store, "three")
        store.find()
        store.put("three")
        expect(store.size == 3 && freed == listOf("one"), "the limit frees the least recently used: $freed")
        row(store, "abc")
        expect(store.find() == "abc again", "a row in use stays")

        // A lower limit (fewer rows) frees the least recently used at once.
        freed.clear()
        store.begin(owner, 100, palette, 1)
        expect(store.size == 1 && freed == listOf("two", "three"), "a lower limit: $freed")
        row(store, "abc")
        expect(store.find() == "abc again", "the most recently used stays")
        store.begin(owner, 100, palette, 3)

        // A new renderer, width or palette clears all, and frees each.
        freed.clear()
        store.begin(owner, 100, intArrayOf(1, 2, 3), 3)
        expect(store.size == 1 && freed.isEmpty(), "the same renderer, width and palette: kept")
        store.begin(owner, 100, intArrayOf(1, 2, 4), 3)
        expect(store.size == 0 && freed == listOf("abc again"), "new colours: cleared, and freed")
        row(store, "x")
        store.find()
        store.put("x")
        store.begin(owner, 120, intArrayOf(1, 2, 4), 3)
        expect(store.size == 0, "a new width: cleared")
        row(store, "x")
        store.find()
        store.put("x")
        store.begin(Any(), 120, intArrayOf(1, 2, 4), 3)
        expect(store.size == 0, "a new renderer: cleared")

        if (failures > 0) {
            System.exit(1)
        }
        println("app-android terminal row store tests: ok")
    }
}
