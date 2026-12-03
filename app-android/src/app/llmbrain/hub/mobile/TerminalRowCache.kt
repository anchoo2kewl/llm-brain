package app.llmbrain.hub.mobile

import android.graphics.Canvas
import android.graphics.RenderNode
import com.termux.terminal.TerminalEmulator
import com.termux.view.TerminalRenderer

/**
 * The terminal's rows as recorded drawings, found by what each row shows ([TerminalRowStore]). A frame records only
 * the rows that are new: when tmux scrolls (a wheel report moves 5 lines), the other rows come again at a new place
 * and draw from their old recording. Main thread only.
 */
internal class TerminalRowCache {
    private val store = TerminalRowStore<RenderNode> { it.discardDisplayList() }

    fun clear() {
        store.clear()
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
        store.begin(renderer, width, term.mColors.mCurrentColors, 3 * term.mRows + 8)
        val pad = lineSpacing / 2 // glyphs taller than the row (icons) draw past it, as without the cache
        for (i in 0 until term.mRows) {
            val row = top + i
            read(term, row, selection)
            var node = store.find()
            // Android frees the drawing of a node that a frame did not draw: a row that comes back records again.
            if (node == null || !node.hasDisplayList()) {
                node = record(term, renderer, row, selection, width, lineSpacing, firstRow, pad)
                store.put(node)
            }
            canvas.save()
            canvas.translate(0f, (i * lineSpacing + firstRow - pad).toFloat())
            canvas.drawRenderNode(node)
            canvas.restore()
        }
    }

    /** Read what `row` shows into the store's row. */
    private fun read(term: TerminalEmulator, row: Int, selection: IntArray?) {
        val screen = term.screen
        val line = screen.allocateFullLineIfNecessary(screen.externalToInternalRow(row))
        val columns = term.mColumns
        store.setText(line.mText, line.spaceUsed)
        val style = store.styles(columns)
        for (c in 0 until columns) {
            style[c] = line.getStyle(c)
        }
        val cursor = term.shouldCursorBeVisible() && term.cursorRow == row
        val extra = store.extra
        extra[0] = columns
        extra[1] = if (term.isReverseVideo) 1 else 0
        extra[2] = if (cursor) term.cursorCol else -1
        extra[3] = if (cursor) term.cursorStyle else -1
        extra[4] = TerminalRules.selectionStart(row, selection)
        extra[5] = TerminalRules.selectionEnd(row, selection, columns)
    }

    private fun record(
        term: TerminalEmulator, renderer: TerminalRenderer, row: Int, selection: IntArray?,
        width: Int, lineSpacing: Int, firstRow: Int, pad: Int,
    ): RenderNode {
        val node = RenderNode("terminal row")
        val h = lineSpacing + 2 * pad
        node.setPosition(0, 0, width, h)
        node.setClipToBounds(false)
        val c = node.beginRecording(width, h)
        val rowsWas = term.mRows
        try {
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
        return node
    }
}
