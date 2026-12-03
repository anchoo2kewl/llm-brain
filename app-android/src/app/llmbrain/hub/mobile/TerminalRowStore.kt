package app.llmbrain.hub.mobile

/**
 * The row cache's keys, without Android: a row's text, styles and extras (cursor, selection and the like) find the
 * drawing made for it. test.sh tests it on the JVM; TerminalRowCache keeps RenderNodes in it. The caller fills the
 * row (setText, styles, extra), then calls find, and put after a miss. Main thread only.
 */
internal class TerminalRowStore<T>(private val free: (T) -> Unit) {
    private class Row<T>(val value: T, val text: CharArray, val style: LongArray, val extra: IntArray)

    // Least recently used first. More than one screen: the rows of a step back and forth stay.
    private val rows = object : LinkedHashMap<Long, Row<T>>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, Row<T>>?): Boolean {
            if (size > limit) {
                eldest?.value?.let { free(it.value) }
                return true
            }
            return false
        }
    }
    private var limit = 0
    private var owner: Any? = null
    private var width = 0
    private var colours = IntArray(0)
    private var hash = 0L

    // The row that is read now, filled again for each row: no allocation for a row that is in the store.
    var text = CharArray(0)
        private set
    var textUsed = 0
        private set
    var style = LongArray(0)
        private set
    val extra = IntArray(EXTRA)

    val size: Int
        get() = rows.size

    /**
     * Start a frame. A new owner (the renderer: a new text size), width or palette clears the store: no old row is
     * right. `limit`: the most rows kept.
     */
    fun begin(owner: Any?, width: Int, palette: IntArray, limit: Int) {
        if (owner !== this.owner || width != this.width || !palette.contentEquals(colours)) {
            clear()
            this.owner = owner
            this.width = width
            colours = palette.copyOf()
        }
        this.limit = limit
        // Fewer rows (the keyboard opened): the least recently used go now, not one for each later put.
        val it = rows.entries.iterator()
        while (rows.size > limit && it.hasNext()) {
            free(it.next().value.value)
            it.remove()
        }
    }

    /** The row's text: the first `used` chars of `from`. The buffer grows only when it is too small. */
    fun setText(from: CharArray, used: Int) {
        if (text.size < used) {
            text = CharArray(used)
        }
        System.arraycopy(from, 0, text, 0, used)
        textUsed = used
    }

    /** The row's style array, one for each column, to fill. */
    fun styles(columns: Int): LongArray {
        if (style.size != columns) {
            style = LongArray(columns)
        }
        return style
    }

    /** The value made for a row that shows the same, or null. */
    fun find(): T? {
        var h = HASH_START
        for (i in 0 until textUsed) {
            h = (h xor text[i].code.toLong()) * HASH_PRIME
        }
        for (s in style) {
            h = (h xor s) * HASH_PRIME
        }
        for (e in extra) {
            h = (h xor e.toLong()) * HASH_PRIME
        }
        hash = h
        val row = rows[h] ?: return null
        return if (same(row)) row.value else null
    }

    /**
     * Keep `value` for the row of the last find. A row with the same hash goes without [free]: a frame can have drawn
     * it already (two rows with one hash), and the garbage collector frees it.
     */
    fun put(value: T) {
        rows[hash] = Row(value, text.copyOf(textUsed), style.copyOf(), extra.copyOf())
    }

    fun clear() {
        for (row in rows.values) {
            free(row.value)
        }
        rows.clear()
    }

    private fun same(row: Row<T>): Boolean {
        if (row.text.size != textUsed) {
            return false
        }
        for (i in 0 until textUsed) {
            if (row.text[i] != text[i]) {
                return false
            }
        }
        return row.style.contentEquals(style) && row.extra.contentEquals(extra)
    }

    companion object {
        const val EXTRA = 6
        private const val HASH_START = -0x340d631b7bdddcdbL // FNV-1a 64-bit offset basis
        private const val HASH_PRIME = 0x100000001b3L
    }
}
