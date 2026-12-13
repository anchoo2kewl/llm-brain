package app.llmbrain.hub.mobile

import com.termux.terminal.TerminalBuffer

/** Check the pinned emulator's inclusive selection and soft-wrap contract with a complete sign-in URL. */
object TerminalBufferLinksTest {
    @JvmStatic fun main(args: Array<String>) {
        val url = "https://signin.example.test/oauth?request_uri=urn%3Aietf%3Aparams%3Aoauth%3Arequest_uri%3Ademo&state=a%2Bb%3D"
        val width = 24
        val buffer = TerminalBuffer(width, 100, 8)
        for ((index, character) in url.withIndex()) {
            buffer.setChar(index % width, index / width, character.code, 0)
            if (index % width == width - 1 && index + 1 < url.length) buffer.setLineWrap(index / width)
        }
        val last = (url.length - 1) / width
        val text = buffer.getSelectedText(0, 0, width - 1, last)
        check(text == url) { "Soft wraps must preserve the full encoded URL" }
        val firstPrefix = buffer.getSelectedText(0, 0, 0, 0)
        check(firstPrefix == "h") { "The selected last column is inclusive" }
        check(TerminalRules.webLink(text, firstPrefix.length - 1) == url) { "First-character tap must open the URL" }
        val endPrefix = buffer.getSelectedText(0, 0, (url.length - 1) % width, last)
        check(TerminalRules.webLink(text, endPrefix.length - 1) == url) { "Last-character tap must keep the complete URL" }
        check(buffer.getSelectedText(20, last, 20, last).isBlank()) { "A tap on trailing blank cells must not open a URL" }
        buffer.clearLineWrap(0)
        check(buffer.getSelectedText(0, 0, width - 1, last).contains('\n')) { "Hard newlines must stay separate" }
        println("app-android terminal buffer link tests: ok")
    }
}
