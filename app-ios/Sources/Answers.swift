import Combine
import Foundation

/// A question of a session with the buttons that answer it. The rules are the same on Android (shared memory 2035,
/// "Phone answer buttons: shared rules for iOS (215) and Android (210)").
struct AnswerAsk: Equatable {
    /// The session, the question, its buttons and since when it waits (`needs_owner_since`). A hidden question stays
    /// hidden while the hub shows the same one; the same question asked again later has a new start time.
    struct Identity: Hashable {
        let ref: TerminalRef
        let ask: String
        let choices: [AskChoice]
        var since: String? = nil
    }

    let identity: Identity
    /// The question as plain text.
    var question: String { plainAsk(identity.ask) }
    var choices: [AskChoice] { identity.choices }

    func move(from index: Int?, backward: Bool) -> Int? {
        guard let last = choices.indices.last else { return nil }
        guard let index, choices.indices.contains(index) else { return backward ? last : 0 }
        return backward ? max(0, index - 1) : min(last, index + 1)
    }
}

enum Answers {
    static let timeoutText = "No answer from the hub. Check the terminal before you answer again."

    /// The buttons of a question: only for a question that takes a choice or yes/no, and only the choices that are
    /// complete. An unknown input gets no buttons: only typed text answers it.
    static func ask(_ terminal: Terminal, ref: TerminalRef) -> AnswerAsk? {
        guard terminal.askKind == "question", terminal.askInput == "choice" || terminal.askInput == "yesno" else { return nil }
        let choices = (terminal.choices ?? []).filter(valid)
        guard !choices.isEmpty else { return nil }
        return AnswerAsk(identity: .init(ref: ref, ask: terminal.ask ?? "", choices: choices,
                                                  since: terminal.needsOwnerSince))
    }

    /// A key, a label, and one or more keys that are each one digit 1-9.
    static func valid(_ choice: AskChoice) -> Bool {
        guard let key = choice.key, !key.isEmpty, let label = choice.label, !label.isEmpty,
              let keys = choice.keys, !keys.isEmpty else { return false }
        // One ASCII byte: "1\u{0301}" is one character too.
        return keys.allSatisfy { $0.utf8.count == 1 && "123456789".contains($0) }
    }

    static func title(_ choice: AskChoice) -> String { "\(choice.key ?? ""). \(choice.label ?? "")" }

    /// `POST /api/terminals/{id}/send`. Nil when the hub took it, else what to show.
    static func send(origin: String, terminal: Int64, json: [String: any Sendable], timeout: TimeInterval = 10) async -> String? {
        struct Sent: Decodable {}
        do {
            _ = try await HubClient(base: origin).post(Paths.send(terminal), json: json, as: Sent.self, timeout: timeout)
            return nil
        } catch let error as HubError where error == .timedOut {
            // The keys can have gone.
            return timeoutText
        } catch {
            return "Not sent: \(error.localizedDescription)"
        }
    }
}

/// The questions that the person answered or hid, per session. One stays hidden until the hub's list shows another
/// question (or none) for that session; then it is forgotten, so the same question later shows again.
@MainActor
final class AnswerMemory: ObservableObject {
    static let shared = AnswerMemory()
    @Published private(set) var hidden: [TerminalRef: AnswerAsk.Identity] = [:]
    /// What the newest list says of each session: a question (with its buttons, or nil for none), or no question.
    private var asks: [TerminalRef: (question: Bool, identity: AnswerAsk.Identity?)] = [:]

    func hide(_ identity: AnswerAsk.Identity) { hidden[identity.ref] = identity }

    /// The hub took an answer. A newer question that the person hid meanwhile stays hidden, and a question that a
    /// fresh list already ended is not hidden: the same question can come again.
    func answered(_ identity: AnswerAsk.Identity) {
        if hidden[identity.ref] == nil && current(identity) { hide(identity) }
    }

    /// The newest list shows this question with these buttons, or no list came yet.
    func current(_ identity: AnswerAsk.Identity) -> Bool {
        asks[identity.ref].map { $0.identity == identity } ?? true
    }

    func shows(_ ask: AnswerAsk) -> Bool { hidden[ask.identity.ref] != ask.identity }

    /// A fresh list from the hub. A session that is not in it keeps what is hidden: a missing row is no new question.
    func saw(_ rows: [(ref: TerminalRef, terminal: Terminal)]) {
        for (ref, terminal) in rows {
            let identity = Answers.ask(terminal, ref: ref)?.identity
            asks[ref] = (terminal.askKind == "question", identity)
            if hidden[ref] != nil && identity != hidden[ref] { hidden[ref] = nil }
        }
    }

    /// The newest list still shows this question, or a question without buttons (the typed part of an answer), for
    /// its session. Unknown sessions count as asking: no list said otherwise.
    func stillAsks(_ identity: AnswerAsk.Identity) -> Bool {
        guard let now = asks[identity.ref] else { return true }
        return now.question && (now.identity == nil || now.identity == identity)
    }
}
