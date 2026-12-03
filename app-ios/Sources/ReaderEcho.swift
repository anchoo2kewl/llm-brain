import Combine
import Foundation

/// A text that the phone sent, shown at once in the Reader until the transcript has it (owner, 2026-12-02: "I would
/// like whatever I want to show up immediately on the phone"). The marks are as in a chat app.
struct Echo: Identifiable, Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        /// On its way: a clock.
        case sending
        /// The hub took the text and its Enter: one green tick.
        case accepted
        /// The connection did not take it: a red mark and Retry.
        case failed
    }

    let id: UUID
    let text: String
    var sentAt: Date
    var state: State
    /// The newest transcript row when the text went. Only a newer row can be this text. Nil when the Reader had no
    /// rows yet: the first page it reads sets it.
    var after: Int64?

    init(text: String, after: Int64?, now: Date = Date()) {
        (id, self.text, sentAt, state, self.after) = (UUID(), text, now, .sending, after)
    }
}

enum ReaderEcho {
    /// After this long without the text in the transcript, the bubble says why: the agent queues input while it works.
    static let queuedAfter: TimeInterval = 120
    /// Bubbles older than this go when the app reads them again.
    static let keptFor: TimeInterval = 24 * 3600

    /// The text as the terminal got it (TerminalWire.cleaned), with spaces and new lines as one space.
    static func normalized(_ text: String) -> String {
        TerminalWire.cleaned(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The transcript's new rows against the waiting bubbles, oldest bubble first. A bubble matches a user row
    /// after its `after` with the same text; each row matches one bubble. Returns the bubbles that are left and the
    /// ids of the rows that matched (they get the double tick). Only a bubble that the hub took matches: a failed
    /// one did not go, and one that still sends can fail yet (then it needs its Retry).
    static func match(_ echoes: [Echo], rows: [ReaderItem]) -> (left: [Echo], delivered: [Int64]) {
        var used = Set<Int64>(), left: [Echo] = []
        let users = rows.filter { $0.kind == .user }
        for echo in echoes {
            guard echo.state == .accepted, let after = echo.after,
                  let row = users.first(where: { $0.id > after && !used.contains($0.id)
                                                  && normalized($0.text) == normalized(echo.text) })
            else {
                left.append(echo)
                continue
            }
            used.insert(row.id)
        }
        return (left, users.map(\.id).filter(used.contains))
    }

    /// Bubbles sent before the Reader read anything have no place in the transcript yet. The Reader's first page
    /// gives it. The oldest such bubbles (not failed: those did not go) can be the last prompts of that page, in their
    /// order: the longest such run matches those prompts. A bubble that still sends can be skipped: it can be absent
    /// from the transcript yet. Only an accepted bubble takes its place from the run; one
    /// that still sends can fail yet, and gets its place when the hub takes it (ReaderEcho.placedOnAccept). Every
    /// other accepted or failed bubble waits for rows after `before`.
    /// shortcut: an old prompt with the same text as a new bubble counts as that bubble; no id tells them apart.
    static func placed(_ echoes: [Echo], firstPage rows: [ReaderItem], before: Int64) -> [Echo] {
        let users = rows.filter { $0.kind == .user }
        let waiting = echoes.indices.filter { echoes[$0].after == nil && echoes[$0].state != .failed }
        let run = (0...min(waiting.count, users.count)).reversed().lazy.compactMap { k in
            aligned(echoes, waiting[...], users.suffix(k))
        }.first ?? []
        var placed = echoes
        for (i, row) in run where placed[i].state == .accepted { placed[i].after = row.id - 1 }
        for i in placed.indices where placed[i].after == nil && placed[i].state != .sending { placed[i].after = before }
        return placed
    }

    /// The bubbles (in order) that are these rows, or nil. A bubble that still sends tries the skip first: its row
    /// then goes to an accepted bubble with the same text. Only a few bubbles wait, so the search stays small.
    private static func aligned(_ echoes: [Echo], _ waiting: ArraySlice<Int>, _ rows: ArraySlice<ReaderItem>) -> [(Int, ReaderItem)]? {
        guard let row = rows.first else { return [] }
        guard let i = waiting.first else { return nil }
        if echoes[i].state == .sending, let rest = aligned(echoes, waiting.dropFirst(), rows) { return rest }
        guard normalized(echoes[i].text) == normalized(row.text),
              let rest = aligned(echoes, waiting.dropFirst(), rows.dropFirst()) else { return nil }
        return [(i, row)] + rest
    }

    /// The place of a bubble without one when the hub takes it. Prompts that no bubble took: `page` is the Reader's
    /// first page, `later` the rows after it. The oldest later prompt with its text came while the text went (as in
    /// `match`); else the first page places it as `placed` does; else it waits after `newest`, the newest row read.
    static func placedOnAccept(_ echoes: [Echo], id: UUID, page: [ReaderItem], later: [ReaderItem],
                               newest: Int64) -> [Echo] {
        guard let i = echoes.firstIndex(where: { $0.id == id }), echoes[i].after == nil else { return echoes }
        var echoes = echoes
        if let row = later.first(where: { normalized($0.text) == normalized(echoes[i].text) }) {
            echoes[i].after = row.id - 1
            return echoes
        }
        return placed(echoes, firstPage: page, before: newest)
    }

    /// The line under an accepted bubble that the transcript does not show yet, after `queuedAfter`.
    static func note(_ echo: Echo, now: Date = Date()) -> String? {
        echo.state == .accepted && now.timeIntervalSince(echo.sentAt) >= queuedAfter
            ? "Queued: the agent reads it after its current step" : nil
    }

    /// The bubbles as the app finds them again: a send that the app did not see end failed, and old ones go.
    static func restored(_ echoes: [Echo], now: Date = Date()) -> [Echo] {
        echoes.filter { now.timeIntervalSince($0.sentAt) < keptFor }.map { echo in
            var echo = echo
            if echo.state == .sending { echo.state = .failed }
            return echo
        }
    }
}

/// The bubbles of each terminal ("hub id/terminal id"), and the transcript rows that a bubble became. They stay
/// across the Reader/Terminal switch, a pause of the app, and a restart (saved in the app's settings).
@MainActor
final class EchoStore: ObservableObject {
    static let shared = EchoStore()

    @Published private(set) var echoes: [String: [Echo]]
    @Published private(set) var delivered: [String: Set<Int64>] = [:]
    /// The newest prompts that the Reader read, per terminal: for a bubble that the hub takes after its row came.
    private var seen: [String: [ReaderItem]] = [:]
    /// The newest row of the Reader's first page (or the row before its first read), per terminal. A reload keeps it: a bubble sent before that page
    /// still sends, and its row can be after it.
    private var pageEnd: [String: Int64] = [:]
    private let defaults: UserDefaults
    private static let saveKey = "readerEchoes"

    init(defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.saveKey)
            .flatMap { try? JSONDecoder().decode([String: [Echo]].self, from: $0) } ?? [:]
        echoes = saved.mapValues { ReaderEcho.restored($0, now: now) }.filter { !$0.value.isEmpty }
    }

    static func key(hub: String, terminal: Int64) -> String { "\(hub)/\(terminal)" }

    /// A new bubble. Returns its id, for the result of the send.
    func add(_ text: String, key: String, after: Int64?, now: Date = Date()) -> UUID {
        let echo = Echo(text: text, after: after ?? known(key), now: now)
        echoes[key, default: []].append(echo)
        save()
        return echo.id
    }

    func mark(_ id: UUID, key: String, _ state: Echo.State) {
        guard let i = echoes[key]?.firstIndex(where: { $0.id == id }) else { return }
        echoes[key]?[i].state = state
        // The transcript can have shown the text while it went: those rows are here, not read again. A bubble sent
        // before the Reader's first page gets its place from them now.
        if state == .accepted, var list = echoes[key], let rows = seen[key] {
            if let end = pageEnd[key] {
                let taken = delivered[key] ?? []
                let free = rows.filter { !taken.contains($0.id) }
                list = ReaderEcho.placedOnAccept(list, id: id, page: free.filter { $0.id <= end },
                                                 later: free.filter { $0.id > end }, newest: known(key) ?? end)
            }
            settle(list, rows: rows, key: key)
        }
        save()
    }

    /// Sends a failed bubble again: a new time and a new place in the transcript, as a new send.
    func retry(_ id: UUID, key: String, after: Int64?, now: Date = Date()) {
        guard var echo = echoes[key]?.first(where: { $0.id == id }) else { return }
        (echo.state, echo.sentAt, echo.after) = (.sending, now, after ?? known(key))
        // Last in the list: the match takes the oldest bubble first, and this one is now the newest.
        echoes[key]?.removeAll { $0.id == id }
        echoes[key]?.append(echo)
        save()
    }

    func remove(_ id: UUID, key: String) {
        echoes[key]?.removeAll { $0.id == id }
        save()
    }

    /// New transcript rows of the terminal. `before` is the newest row id before these rows (the Reader's whole first
    /// page for its first page). A bubble without a place gets one here (ReaderEcho.placed).
    func read(_ rows: [ReaderItem], key: String, before: Int64, firstPage: Bool) {
        // shortcut: the last 50 prompts in memory only; a send that takes longer than 50 prompts to end can miss its row.
        let prompts = Dictionary((seen[key, default: []] + rows.filter { $0.kind == .user }).map { ($0.id, $0) }) { $1 }
        seen[key] = Array(prompts.values.sorted { $0.id < $1.id }.suffix(50))
        if pageEnd[key] == nil { pageEnd[key] = before }
        guard let saved = echoes[key], !saved.isEmpty else { return }
        // A row that a bubble took places no other bubble.
        let fresh = rows.filter { !(delivered[key]?.contains($0.id) ?? false) }
        let list = ReaderEcho.placed(saved, firstPage: firstPage ? fresh : [], before: before)
        settle(list, rows: rows, key: key)
        if echoes[key] != saved { save() }
    }

    /// The newest row that the store read for the terminal. A text sent now is newer: the Reader can have closed
    /// and opened again without rows, but the rows that the store read stay.
    private func known(_ key: String) -> Int64? {
        [pageEnd[key], seen[key]?.last?.id].compactMap { $0 }.max()
    }

    /// The bubbles against rows: the matched ones go, and their rows get the double tick.
    private func settle(_ list: [Echo], rows: [ReaderItem], key: String) {
        // A row that a bubble took is not taken again, also when a reload reads it again.
        let taken = delivered[key] ?? []
        let result = ReaderEcho.match(list, rows: rows.filter { !taken.contains($0.id) })
        if !result.delivered.isEmpty { delivered[key, default: []].formUnion(result.delivered) }
        if result.left != echoes[key] { echoes[key] = result.left }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(echoes.filter { !$0.value.isEmpty }) { defaults.set(data, forKey: Self.saveKey) }
    }
}
