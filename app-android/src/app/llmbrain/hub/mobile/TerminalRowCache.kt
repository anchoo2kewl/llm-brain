package app.llmbrain.hub.mobile

import android.graphics.Canvas
import android.graphics.RenderNode
import com.termux.terminal.TerminalEmulator
import com.termux.view.TerminalRenderer

/**
 * The terminal's rows as recorded drawings, found by what each row shows. A frame records only the rows that are
 * new: when tmux scrolls (a wheel report moves 5 lines), the other rows come again at a new place and draw from their
 * old recording. Recording the Termux renderer's text for every row of every frame was most of a slow drag's frame
 * on an S25 Ultra ("slow issue draw commands"). Main thread only.
 */
internal class TerminalRowCache {
    private class Row(val node: RenderNode, val text: CharArray, val style: LongArray, val extra: IntArray)

    // Least recently drawn first. More than one screen: the rows of a step back and forth stay.
    private val rows = object : LinkedHashMap<Long, Row>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, Row>?): Boolean {
            if (size > limit) {
                eldest?.value?.node?.discardDisplayList()
                return true
            }
            return false
        }
    }
    private var limit = 0
    private var renderer: TerminalRenderer? = null
    private var width = 0
    private var colours = IntArray(0)

    // What this frame's row shows, filled again for each row: no allocation for a row that is in the cache.
    private var text = CharArray(0)
    private var style = LongArray(0)
    private val extra = IntArray(EXTRA)

    fun clear() {
        for (row in rows.values) {
            row.node.discardDisplayList()
        }
        rows.clear()
    }

    /**
     * Draw the screen from `top` as [TerminalRenderer.render] does, row by row. `selection`: column and row of the
     * start, then of the end, or null. The renderer draws row r at r * lineSpacing + firstRow.
     */
    fun draw(
        term: TerminalEmulator, canvas: Canvas, renderer: TerminalRenderer, top: Int, selection: IntArray?,
        width: Int, lineSpacing: Int, firstRow: Int,
    ) {
        if (width <= 0 || lineSpacing <= 0) {
            return // before the layout
        }
        val palette = term.mColors.mCurrentColors
        if (renderer !== this.renderer || width != this.width || !palette.contentEquals(colours)) {
            clear() // a new text size, width or colours: no old row is right
            this.renderer = renderer
            this.width = width
            colours = palette.copyOf()
        }
        limit = 3 * term.mRows + 8
        val pad = lineSpacing / 2 // glyphs taller than the row (icons) draw past it, as without the cache
        for (i in 0 until term.mRows) {
            val row = top + i
            val hash = read(term, row, selection)
            var cached = rows[hash]
            // Android frees the drawing of a node that a frame did not draw: a row that comes back records again.
            if (cached == null || !cached.node.hasDisplayList() || !same(cached)) {
                cached?.node?.discardDisplayList()
                cached = record(term, renderer, row, selection, width, lineSpacing, firstRow, pad)
                rows[hash] = cached
            }
            canvas.save()
            canvas.translate(0f, (i * lineSpacing + firstRow - pad).toFloat())
            canvas.drawRenderNode(cached.node)
            canvas.restore()
        }
    }

    /** Read what `row` shows into text, style and extra, and return its hash. */
    private fun read(term: TerminalEmulator, row: Int, selection: IntArray?): Long {
        val screen = term.screen
        val line = screen.allocateFullLineIfNecessary(screen.externalToInternalRow(row))
        val used = line.spaceUsed
        val columns = term.mColumns
        if (text.size != used) {
            text = CharArray(used)
        }
        if (style.size != columns) {
            style = LongArray(columns)
        }
        System.arraycopy(line.mText, 0, text, 0, used)
        for (c in 0 until columns) {
            style[c] = line.getStyle(c)
        }
        val cursor = term.shouldCursorBeVisible() && term.cursorRow == row
        extra[0] = columns
        extra[1] = if (term.isReverseVideo) 1 else 0
        extra[2] = if (cursor) term.cursorCol else -1
        extra[3] = if (cursor) term.cursorStyle else -1
        extra[4] = TerminalRules.selectionStart(row, selection)
        extra[5] = TerminalRules.selectionEnd(row, selection, columns)
        var h = HASH_START
        for (ch in text) {
            h = (h xor ch.code.toLong()) * HASH_PRIME
        }
        for (s in style) {
            h = (h xor s) * HASH_PRIME
        }
        for (e in extra) {
            h = (h xor e.toLong()) * HASH_PRIME
        }
        return h
    }

    private fun same(row: Row): Boolean {
        return row.text.contentEquals(text) && row.style.contentEquals(style) && row.extra.contentEquals(extra)
    }

    private fun record(
        term: TerminalEmulator, renderer: TerminalRenderer, row: Int, selection: IntArray?,
        width: Int, lineSpacing: Int, firstRow: Int, pad: Int,
    ): Row {
        val node = RenderNode("terminal row")
        val h = lineSpacing + 2 * pad
        node.setPosition(0, 0, width, h)
        node.setClipToBounds(false)
        val c = node.beginRecording(width, h)
        val rowsWas = term.mRows
        try {
            if (term.isReverseVideo) {
                c.clipRect(0, pad, width, pad + lineSpacing) // the renderer fills all it may draw on
            }
            c.translate(0f, (pad - firstRow).toFloat())
            // render draws mRows rows from its top row and reads mRows once: 1 draws this row only.
            term.mRows = 1
            if (selection == null) {
                renderer.render(term, c, row, -1, -1, -1, -1)
            } else {
                renderer.render(term, c, row, selection[1], selection[3], selection[0], selection[2])
            }
        } finally {
            term.mRows = rowsWas
            node.endRecording()
        }
        return Row(node, text.copyOf(), style.copyOf(), extra.copyOf())
    }

    private companion object {
        const val EXTRA = 6
        const val HASH_START = -0x340d631b7bdddcdbL // FNV-1a 64-bit offset basis
        const val HASH_PRIME = 0x100000001b3L
    }
}
