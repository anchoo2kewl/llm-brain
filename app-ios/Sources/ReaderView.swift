import SwiftUI

/// The Reader's rows for one transcript. It asks the hub only for the messages after the last one it has.
@MainActor
final class ReaderModel: ObservableObject {
    @Published private(set) var items: [ReaderItem] = []
    @Published private(set) var loaded = false
    @Published private(set) var problem: String?
    /// Goes up when the list must go to the newest row.
    @Published private(set) var scrolls = 0
    /// Set by the list: true while its newest row is on the screen.
    var bottomVisible = true

    func linkText(for id: Int64, at address: String) -> String {
        guard terminal == id, origin == address else { return "" }
        return items.suffix(16).map { String($0.text.suffix(2048)) }.joined(separator: "\n")
    }

    private var session: Int64 = 0
    private var terminal: Int64 = 0
    private var origin = ""
    private var after: Int64 = 0
    /// Set when the hub has no JSON route: then the Reader reads the HTML page.
    private var html = false
    private var task: Task<Void, Never>?
    /// The bubbles of this terminal (EchoStore) meet the transcript's new rows here.
    private var echoKey = ""

    /// Starts to read `session` from `origin`, or goes on with it. A new session starts with an empty list.
    func start(session: Int64, terminal: Int64, origin: String, echoKey: String) {
        self.terminal = terminal
        self.echoKey = echoKey
        if session != self.session {
            stop()
            // A 404 can also mean one session that the JSON route does not know: each session asks it again.
            (self.session, after, items, loaded, problem, html) = (session, 0, [], false, nil, false)
        }
        // The hub can move to another of its addresses.
        if origin != self.origin { stop() }
        self.origin = origin
        guard task == nil, session > 0 else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let live = await self?.poll(origin: origin) else { return }
                try? await Task.sleep(nanoseconds: UInt64(ReaderFeed.pollDelay(live: live) * 1e9))
            }
        }
    }

    /// The transcript that this Reader read for `terminal`, if any.
    func session(of terminal: Int64) -> Int64? {
        session > 0 && self.terminal == terminal ? session : nil
    }

    /// The newest transcript row of `terminal` that the Reader has read, for a new bubble. Nil before its first page.
    func newest(terminal: Int64?) -> Int64? {
        loaded && terminal == self.terminal ? after : nil
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// One ask. Returns whether the conversation is live.
    private func poll(origin: String) async -> Bool {
        let (session, after) = (session, after)
        do {
            let page = try await fetch(origin: origin, session: session, after: after)
            guard session == self.session, after == self.after, !Task.isCancelled else { return true }
            // The cursor is the hub's: a result folded into a tool row has a higher id than the row.
            if let last = page.last, last > after { self.after = last }
            let follow = ReaderFeed.follows(firstPage: !loaded, bottomVisible: bottomVisible)
            if !page.rows.isEmpty { items = ReaderFeed.merged(items, page.rows) }
            // A bubble sent before the first page counts that whole page as older than itself.
            EchoStore.shared.read(page.rows, key: echoKey, before: loaded ? after : self.after, firstPage: !loaded)
            if follow && (!page.rows.isEmpty || !loaded) { scrolls += 1 }
            (loaded, problem) = (true, nil)
            return page.live
        } catch {
            // A stop or a change of session cancels the ask: that is no problem to show.
            if !Task.isCancelled && session == self.session { problem = error.localizedDescription }
            return true
        }
    }

    /// The JSON route first; the HTML page on a hub without it. A large first page is read away from the main thread.
    private func fetch(origin: String, session: Int64, after: Int64) async throws
        -> (rows: [ReaderItem], live: Bool, last: Int64?) {
        let client = try HubClient(base: origin)
        if !html {
            let (data, reply) = try await client.page(ReaderFeed.jsonPath(session: session, after: after))
            // A change of session while this waited: its answer is not for the new session.
            guard !Task.isCancelled, session == self.session else { throw CancellationError() }
            if ReaderFeed.lacksJSON(status: reply.statusCode) {
                html = true
            } else {
                guard (200..<300).contains(reply.statusCode) else {
                    throw HubError(HubClient.failure(status: reply.statusCode, body: data))
                }
                guard let page = await Task.detached(operation: { ReaderFeed.page(json: data) }).value else {
                    throw HubError("The hub sent a page that the app cannot read.")
                }
                return page
            }
        }
        let (data, reply) = try await client.page(ReaderFeed.path(session: session, after: after))
        guard (200..<300).contains(reply.statusCode) else { throw HubError(HubClient.failure(status: reply.statusCode, body: data)) }
        let rows = await Task.detached { ReaderFeed.parse(String(decoding: data, as: UTF8.self)) }.value
        return (rows, reply.value(forHTTPHeaderField: "X-Live") == "true",
                reply.value(forHTTPHeaderField: "X-Last-Id").flatMap(Int64.init))
    }
}

/// A native view of the conversation: prompts, answers with their Markdown, and tool calls on one line each.
struct ReaderView: View {
    @ObservedObject var model: ReaderModel
    /// False for a session without a transcript, such as a shell.
    let hasTranscript: Bool
    /// The texts this phone sent, until the transcript shows them.
    @ObservedObject var store: EchoStore
    let echoKey: String?
    let retry: (Echo) -> Void
    @State private var open: Set<Int64> = []
    private let bottom = "bottom"

    var body: some View {
        if !hasTranscript {
            note("No transcript for this session yet. A shell has none. Switch to Terminal to see its screen.")
        } else if !model.loaded {
            VStack(spacing: 12) {
                ProgressView().tint(Look.muted)
                if let problem = model.problem { Text(problem).font(.hub(.footnote)).foregroundStyle(Look.waiting) }
                // A sent text and its Retry show also when the transcript does not load. Many of them scroll.
                if !echoes.isEmpty {
                    ScrollView { VStack(spacing: 12) { ForEach(echoes) { bubble($0) } }.padding(.horizontal, 12) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Look.background)
        } else {
            ScrollViewReader { proxy in
                List {
                    ForEach(model.items) { item in
                        row(item).listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                            .listRowSeparator(.hidden).listRowBackground(Look.background)
                    }
                    ForEach(echoes) { echo in
                        bubble(echo).listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                            .listRowSeparator(.hidden).listRowBackground(Look.background)
                    }
                    Color.clear.frame(height: 8).id(bottom)
                        .listRowSeparator(.hidden).listRowBackground(Look.background)
                        .onAppear { model.bottomVisible = true }
                        .onDisappear { model.bottomVisible = false }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .background(Look.background)
                .onAppear { proxy.scrollTo(bottom, anchor: .bottom) }
                .onChange(of: model.scrolls) { _ in
                    // After the new rows are laid out.
                    DispatchQueue.main.async { proxy.scrollTo(bottom, anchor: .bottom) }
                }
                // A text the person just sent shows at the bottom at once.
                // Only a new bubble: a bubble that the transcript replaced must not move a person who reads above.
                .onChange(of: echoes.count) { [before = echoes.count] count in
                    if count > before { DispatchQueue.main.async { proxy.scrollTo(bottom, anchor: .bottom) } }
                }
                .overlay(alignment: .top) {
                    if let problem = model.problem {
                        Text(problem).font(.hub(.caption2)).foregroundStyle(Look.waiting).padding(6)
                            .frame(maxWidth: .infinity).background(Look.card)
                    }
                }
            }
        }
    }

    private var echoes: [Echo] { echoKey.flatMap { store.echoes[$0] } ?? [] }

    /// A prompt, with two green ticks when it is a text that this phone sent and the transcript now shows.
    private func prompt(_ text: String, mark: some View) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("❯").font(.hub(.body, bold: true)).foregroundStyle(Look.accent)
            Text(text).font(.hub(.body)).foregroundStyle(Look.text).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            mark
        }
        .padding(10)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 12))
    }

    /// A sent text that the transcript does not show yet: a clock (sending), one green tick (the hub took it), or a
    /// red mark with Retry. After two minutes with one tick, a line says that the agent queued it.
    private func remove(_ echo: Echo) {
        if let key = echoKey { store.remove(echo.id, key: key) }
    }

    private func bubble(_ echo: Echo) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            prompt(echo.text, mark: echoMark(echo.state))
            if echo.state == .failed {
                // Enter can fail after the text went: then a Retry types the text again.
                Text("Not sent, or not all of it. Check the terminal, then Retry.").font(.hub(.footnote))
                    .foregroundStyle(Look.bad).multilineTextAlignment(.trailing)
                HStack(spacing: 16) {
                    // Borderless: in a List row, a plain button style runs every button of the row on a tap.
                    Button("Retry") { retry(echo) }.font(.hub(.footnote, bold: true)).frame(minHeight: 44)
                        .buttonStyle(.borderless)
                    Button("Remove") { remove(echo) }.font(.hub(.footnote)).foregroundStyle(Look.muted)
                        .frame(minHeight: 44).buttonStyle(.borderless)
                }
            } else if echo.state == .accepted {
                // Once, when the note is due.
                TimelineView(.explicit([echo.sentAt.addingTimeInterval(ReaderEcho.queuedAfter)])) { time in
                    if let note = ReaderEcho.note(echo, now: time.date) {
                        Text(note).font(.hub(.caption2)).foregroundStyle(Look.muted)
                    }
                }
            }
        }
        // A bubble that the transcript never shows (for example a text the agent dropped) can go.
        .contextMenu { Button(role: .destructive) { remove(echo) } label: { Label("Remove", systemImage: "trash") } }
    }

    @ViewBuilder private func echoMark(_ state: Echo.State) -> some View {
        switch state {
        case .sending:
            Image(systemName: "clock").font(.caption).foregroundStyle(Look.muted).accessibilityLabel("Sending")
        case .accepted:
            Text("✓").font(.hub(.footnote, bold: true)).foregroundStyle(Look.good).accessibilityLabel("Sent to the hub")
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Look.bad).accessibilityLabel("Not sent")
        }
    }

    @ViewBuilder private func row(_ item: ReaderItem) -> some View {
        switch item.kind {
        case .user:
            if let key = echoKey, store.delivered[key]?.contains(item.id) == true {
                prompt(item.text, mark: Text("✓✓").font(.hub(.footnote, bold: true)).foregroundStyle(Look.good)
                    .accessibilityLabel("In the conversation"))
            } else {
                prompt(item.text, mark: EmptyView())
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(item.blocks.enumerated()), id: \.offset) { _, block in self.block(block) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .tool:
            fold(item, line: ReaderFeed.toolLine(item), symbol: "wrench.and.screwdriver") {
                if !item.text.isEmpty { code(item.text) }
                if let output = item.output { code(output, failed: item.failed) }
            }
        case .result:
            fold(item, line: "Result: " + firstLine(item.text), symbol: "arrow.turn.down.right") { code(item.text, failed: item.failed) }
        case .thinking:
            fold(item, line: "Thinking…", symbol: "brain") { plain(item.text) }
        case .context:
            fold(item, line: "Context: " + firstLine(item.text), symbol: "info.circle") { plain(item.text) }
        }
    }

    /// One line that opens on a tap. The body is made only when it is open.
    private func fold<Body: View>(_ item: ReaderItem, line: String, symbol: String,
                                  @ViewBuilder body: () -> Body) -> some View {
        let isOpen = open.contains(item.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if isOpen { open.remove(item.id) } else { open.insert(item.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.caption2.bold())
                    Image(systemName: symbol).font(.caption)
                    Text(line).font(.hub(.footnote)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(item.failed ? Look.bad : Look.muted)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Closes the details" : "Shows the details")
            if isOpen { body() }
        }
    }

    @ViewBuilder private func block(_ block: ReaderBlock) -> some View {
        switch block {
        case .heading(let text):
            Text(inline(text)).font(.hub(.headline)).foregroundStyle(Look.text)
        case .code(let text):
            code(text)
        case .text(let text):
            Text(inline(text)).font(.hub(.body)).foregroundStyle(Look.text).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Bold, italic, code and links inside a line. Line breaks stay.
    private func inline(_ text: String) -> AttributedString {
        ReaderLinks.linked((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text))
    }

    /// Long output is cut: the terminal has all of it.
    private func code(_ text: String, failed: Bool = false) -> some View {
        let limit = 6000
        let shown = text.count > limit ? String(text.prefix(limit)) + "\n… (\(text.count - limit) more characters)" : text
        return ScrollView(.horizontal, showsIndicators: false) {
            Text(ReaderLinks.linked(AttributedString(shown.isEmpty ? "(no output)" : shown))).font(.hub(.caption)).foregroundStyle(failed ? Look.bad : Look.text)
                .textSelection(.enabled).padding(8)
        }
        .background(Look.terminal, in: RoundedRectangle(cornerRadius: 8))
    }

    private func plain(_ text: String) -> some View {
        Text(text).font(.hub(.footnote)).foregroundStyle(Look.muted).textSelection(.enabled)
    }

    private func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.hub(.footnote)).foregroundStyle(Look.muted).multilineTextAlignment(.center).padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Look.background)
    }
}
