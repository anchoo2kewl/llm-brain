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
    /// gives it. The oldest such bubbles can be the last prompts of that page (they came before the Reader, in their
    /// order): the longest such run matches those prompts. Every other such bubble waits for rows after the page
    /// (`before`). A bubble that still sends keeps no place: when the hub takes it, the prompts read so far place it
    /// (ReaderEcho.placedOnAccept). shortcut: an old prompt with the same text as a new bubble counts as that bubble; no id tells them apart.
    static func placed(_ echoes: [Echo], firstPage rows: [ReaderItem], before: Int64) -> [Echo] {
        let users = rows.filter { $0.kind == .user }
        let waiting = echoes.indices.filter { echoes[$0].after == nil && echoes[$0].state == .accepted }
        let run = (0...min(waiting.count, users.count)).reversed().first { k in
            zip(waiting.prefix(k), users.suffix(k)).allSatisfy { normalized(echoes[$0].text) == normalized($1.text) }
        } ?? 0
        var placed = echoes
        for (i, row) in zip(waiting.prefix(run), users.suffix(run)) { placed[i].after = row.id - 1 }
        for i in placed.indices where placed[i].after == nil && placed[i].state != .sending { placed[i].after = before }
        return placed
    }

    /// The place of a bubble without one when the hub takes it: the newest prompt read so far with its text that no
    /// other bubble took (it came while the text went), else after all of them.
    static func placedOnAccept(_ echo: Echo, seen rows: [ReaderItem], taken: Set<Int64>) -> Echo {
        guard echo.after == nil, let newest = rows.last else { return echo }
        var echo = echo
        let row = rows.last { !taken.contains($0.id) && normalized($0.text) == normalized(echo.text) }
        echo.after = row.map { $0.id - 1 } ?? newest.id
        return echo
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
        let echo = Echo(text: text, after: after, now: now)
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
            list[i] = ReaderEcho.placedOnAccept(list[i], seen: rows, taken: delivered[key] ?? [])
            settle(list, rows: rows, key: key)
        }
        save()
    }

    /// Sends a failed bubble again: a new time and a new place in the transcript, as a new send.
    func retry(_ id: UUID, key: String, after: Int64?, now: Date = Date()) {
        guard var echo = echoes[key]?.first(where: { $0.id == id }) else { return }
        (echo.state, echo.sentAt, echo.after) = (.sending, now, after)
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
        guard let saved = echoes[key], !saved.isEmpty else { return }
        // A row that a bubble took places no other bubble.
        let fresh = rows.filter { !(delivered[key]?.contains($0.id) ?? false) }
        let list = ReaderEcho.placed(saved, firstPage: firstPage ? fresh : [], before: before)
        settle(list, rows: rows, key: key)
        if echoes[key] != saved { save() }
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
