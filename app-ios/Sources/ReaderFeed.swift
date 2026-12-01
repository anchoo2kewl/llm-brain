import Foundation

/// One row of the Reader: a prompt, an answer, a tool call with its result, or a part that stays closed.
struct ReaderItem: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case user, assistant, tool, result, thinking, context }
    let id: Int64
    let kind: Kind
    /// The prompt, the answer, the thinking or the context. For a tool call: its input. For a result: its output.
    var text: String
    /// A tool call's name, and its output when the same page holds the result.
    var tool = ""
    var output: String?
    var failed = false
    /// An answer as blocks, made when the page is read, so that a row draws without parsing.
    var blocks: [ReaderBlock] = []
}

enum ReaderBlock: Equatable, Sendable {
    case text(String), heading(String), code(String)
}

/// The Reader's data: the hub's chat view of a conversation, `GET /sessions/{id}/more?view=chat&after=N`.
/// With after=0 the hub sends the newest 400 messages, then only the ones after `X-Last-Id`.
/// shortcut: this reads the HTML of the "item" template (hub parts.html); move to a JSON API when the hub has one.
enum ReaderFeed {
    static func path(session: Int64, after: Int64) -> String { "/sessions/\(session)/more?view=chat&after=\(after)" }

    /// The rows of one page. The hub escapes all text, so a message's start cannot occur in its text.
    static func parse(_ html: String) -> [ReaderItem] {
        html.components(separatedBy: "<div class=\"msg ").dropFirst().compactMap(item)
    }

    private static func item(_ part: String) -> ReaderItem? {
        guard let head = match(#"^(\w+) k-(\w+)( meta)?" id="m(\d+)""#, part), let id = Int64(head[3]) else { return nil }
        let (role, kind, meta) = (head[0], head[1], !head[2].isEmpty)
        switch kind {
        case "tool_use":
            var row = ReaderItem(id: id, kind: .tool,
                                 text: match(#"<div class="lbl">input</div><pre>(.*?)</pre>"#, part).map { unescape($0[0]) } ?? "")
            row.tool = match(#"<span class="tname">(.*?)</span>"#, part).map { unescape($0[0]) } ?? "tool"
            if let result = match(#"<div class="lbl" id="m\d+">(\w+)</div><pre class="(\w*)">(.*?)</pre>"#, part) {
                row.output = unescape(result[2])
                row.failed = result[0] == "error"
            }
            return row
        case "tool_result":
            guard let result = match(#"<pre class="(\w*)">(.*?)</pre>"#, part) else { return nil }
            var row = ReaderItem(id: id, kind: .result, text: unescape(result[1]))
            row.failed = result[0] == "err"
            return row
        default:
            let text = match(#"<div class="txt(?: clamp)?">(.*?)</div>"#, part).map { unescape($0[0]) } ?? ""
            if kind == "thinking" { return ReaderItem(id: id, kind: .thinking, text: text) }
            if meta { return ReaderItem(id: id, kind: .context, text: text) }
            if role == "user" { return ReaderItem(id: id, kind: .user, text: text) }
            var row = ReaderItem(id: id, kind: .assistant, text: text)
            row.blocks = blocks(text)
            return row
        }
    }

    /// The capture groups of the first match, "" for a group that did not take part.
    private static func match(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }

    /// Go's html/template writes &lt; &gt; &amp; and numeric forms such as &#34; &#39; &#43;.
    static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = "", rest = Substring(text)
        let named = ["lt": "<", "gt": ">", "amp": "&", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}"]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semi = after.prefix(10).firstIndex(of: ";") {
                let name = String(after[..<semi])
                var value: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    value = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else if name.hasPrefix("#") {
                    value = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else {
                    value = named[name]
                }
                if let value {
                    out += value
                    rest = after[after.index(after: semi)...]
                    continue
                }
            }
            out += "&"
            rest = after
        }
        return out + rest
    }

    /// Markdown as blocks: fenced code, headings, and text. The view renders the marks inside a text block.
    static func blocks(_ markdown: String) -> [ReaderBlock] {
        var out: [ReaderBlock] = [], text: [String] = [], code: [String]?
        func flush() {
            let joined = text.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { out.append(.text(joined)) }
            text = []
        }
        for line in markdown.components(separatedBy: "\n") {
            let bare = line.trimmingCharacters(in: .whitespaces)
            if bare.hasPrefix("```") {
                if let open = code {
                    out.append(.code(open.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    code = []
                }
            } else if code != nil {
                code?.append(line)
            } else if let heading = match(#"^#{1,6}\s+(.+)$"#, bare) {
                flush()
                out.append(.heading(heading[0]))
            } else {
                text.append(line)
            }
        }
        if let open = code { out.append(.code(open.joined(separator: "\n"))) } // an answer still being written
        flush()
        return out
    }

    /// A tool call on one line, as the CLI shows it: Bash(git status), Read(main.go).
    static func toolLine(_ row: ReaderItem) -> String {
        var arg = ""
        if let data = row.text.data(using: .utf8),
           let input = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            for key in ["command", "file_path", "path", "pattern", "url", "query", "description", "prompt"] {
                if let value = input[key] as? String, !value.isEmpty { arg = value; break }
            }
        } else {
            arg = row.text
        }
        arg = arg.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if arg.count > 120 { arg = String(arg.prefix(119)) + "…" }
        return arg.isEmpty ? row.tool : "\(row.tool)(\(arg))"
    }

    /// New rows go after the old ones. A row that is there already stays as it is.
    static func merged(_ old: [ReaderItem], _ new: [ReaderItem]) -> [ReaderItem] {
        let last = old.last?.id ?? 0
        return old + new.filter { $0.id > last }
    }

    /// The follow rule: after an update, go to the newest row on the first page, or when the newest row was on the
    /// screen before the update. A person who scrolled up keeps the place. Android uses the same rule
    /// (ListView's TRANSCRIPT_MODE_NORMAL).
    static func follows(firstPage: Bool, bottomVisible: Bool) -> Bool { firstPage || bottomVisible }

    /// Seconds to the next ask: soon while the agent writes, less often for a conversation that has stopped.
    static func pollDelay(live: Bool) -> Double { live ? 2 : 10 }
}
