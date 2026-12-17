import Foundation

/// The sessions of all hubs in the groups that the first screen shows. It uses the Mac sidebar's rules.
struct SessionBoard {
    /// A session that waits for you, from any depth: the longest wait first.
    var needsYou: [Machine.Entry] = []
    /// Top-level sessions that work, or have a child that works. Children stay under their parent.
    var working: [Machine.Entry] = []
    /// The other open top-level sessions: most recent first.
    var quiet: [Machine.Entry] = []

    var isEmpty: Bool { needsYou.isEmpty && working.isEmpty && quiet.isEmpty }
    /// Each open session once, in the order of the screen: for the switcher.
    var everything: [Machine.Entry] {
        var seen = Set<TerminalRef>()
        return (needsYou + (working + quiet).flatMap(\.all)).filter { seen.insert($0.ref).inserted }
    }

    /// `terminals` pairs each terminal with the first address of its hub. `machine` limits the board to one host.
    init(terminals: [(hub: String, terminal: Terminal)], machine: String? = nil) {
        let shown = terminals.filter { machine == nil || $0.terminal.host == machine }
        let top = machines(terminals: shown, live: [], nodes: []).flatMap(\.terminals)
        let every = top.flatMap(\.all)
        let waiting = needsQueue(every)
        needsYou = waiting.compactMap { ref in every.first { $0.ref == ref } }
        for entry in top.sorted(by: mostRecentFirst) {
            // A parent that waits for you shows once, at the top, unless it has children to show.
            if waiting.contains(entry.ref) && entry.children.isEmpty { continue }
            if entry.all.contains(where: { $0.terminal.state == .working }) { working.append(entry) } else { quiet.append(entry) }
        }
    }
}

/// What an agent asks, as plain text: no Markdown marks, and without the note that the hub puts before some.
func plainAsk(_ ask: String) -> String {
    var text = ask.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
    let note = "Terminal notification (verify the screen before answering): "
    if text.hasPrefix(note) { text.removeFirst(note.count) }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The form of a new session: `POST /terminals/new`.
struct NewSession {
    var machine = ""
    var cli = CLI.claude
    var folder = ""
    var prompt = ""
    var category = ""

    var form: [(String, String)] {
        [("host", machine), ("cli", cli.rawValue), ("path", folder.trimmingCharacters(in: .whitespaces)),
         ("prompt", prompt), ("format", "json")] + (category.isEmpty ? [] : [("category", category)])
    }
}

extension Terminal {
    var lockPrefix: String {
        guard let category, !category.isEmpty else { return "" }
        return "🔒 \(category) · "
    }
}
