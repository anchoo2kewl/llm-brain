// Tests of the answer buttons: which choices get a button, and when a hidden question shows again. test.sh builds
// this file as main.swift with the core files, SessionBoard.swift and Answers.swift.
import Foundation

setvbuf(stdout, nil, _IONBF, 0)
var failures = 0
func expect(_ ok: Bool, _ what: String) {
    if !ok {
        failures += 1
        print("FAIL: \(what)")
    }
}

func row(kind: String? = "question", input: String? = "choice", ask: String = "Which **host**?",
         choices: [AskChoice]? = [AskChoice(key: "1", keys: ["1"], label: "First", detail: "Under it")],
         since: String? = nil) -> Terminal {
    var t = Terminal(id: 7, title: "t", host: "m", cli: "Claude Code", provider: "claude", cwd: "~", status: "live",
                     updated: "", ask: ask, askKind: kind)
    (t.askInput, t.choices, t.needsOwnerSince) = (input, choices, since)
    return t
}
let ref = TerminalRef(hub: "http://127.0.0.1:8787", id: 7)

// MARK: which questions get buttons

let ask = Answers.ask(row(), ref: ref)
let menu = Answers.ask(row(choices: [AskChoice(key: "1", keys: ["1"], label: "First"),
                                     AskChoice(key: "2", keys: ["2"], label: "Second")]), ref: ref)!
expect(menu.move(from: nil, backward: false) == 0, "forward starts on the first answer")
expect(menu.move(from: nil, backward: true) == 1, "backward starts on the last answer")
expect(menu.move(from: 0, backward: false) == 1 && menu.move(from: 1, backward: true) == 0, "move between answers")
expect(menu.move(from: 1, backward: false) == 1 && menu.move(from: 0, backward: true) == 0, "stop at each end")
expect(ask?.question == "Which host?" && ask?.choices.count == 1, "a question with a choice gets a button")
expect(Answers.ask(row(input: "yesno"), ref: ref) != nil, "yes/no gets buttons")
expect(Answers.ask(row(kind: "done"), ref: ref) == nil, "a finished turn gets none")
expect(Answers.ask(row(kind: "error"), ref: ref) == nil, "an error gets none")
expect(Answers.ask(row(input: nil), ref: ref) == nil, "an unknown input gets none: the text box only")
expect(Answers.ask(row(input: "text"), ref: ref) == nil, "another input gets none")
expect(Answers.ask(row(input: "yesno", choices: nil), ref: ref) == nil, "yes/no without choices: no keys made up")
expect(Answers.ask(row(choices: [AskChoice(key: "1", keys: ["10"], label: "x")]), ref: ref) == nil,
       "no complete choice: no buttons")

// MARK: which choices are complete

expect(Answers.valid(AskChoice(key: "1", keys: ["1"], label: "a")), "key, label and a digit")
expect(Answers.valid(AskChoice(key: "9", keys: ["9", "2"], label: "a")), "more digits")
for (bad, what) in [(AskChoice(key: "", keys: ["1"], label: "a"), "empty key"), (AskChoice(keys: ["1"], label: "a"), "no key"),
                    (AskChoice(key: "1", keys: ["1"], label: ""), "empty label"), (AskChoice(key: "1", keys: [], label: "a"), "no keys"),
                    (AskChoice(key: "1", keys: ["0"], label: "a"), "zero"), (AskChoice(key: "1", keys: ["12"], label: "a"), "two digits"),
                    (AskChoice(key: "1", keys: ["Enter"], label: "a"), "a key name"), (AskChoice(key: "1", keys: ["1", "x"], label: "a"), "one bad key"),
                    (AskChoice(key: "1", keys: ["١"], label: "a"), "another digit script"),
                    (AskChoice(key: "1", keys: ["1\u{0301}"], label: "a"), "a digit with a mark"),
                    (AskChoice(key: "1", keys: ["1\u{FE0F}\u{20E3}"], label: "a"), "a keycap")] {
    expect(!Answers.valid(bad), "no button: \(what)")
}
let mixed = Answers.ask(row(choices: [AskChoice(key: "1", keys: ["1"], label: "a"), AskChoice(key: "2", keys: ["x"], label: "b"),
                                      AskChoice(key: "3", keys: ["3"], label: "Type something.", text: true)]), ref: ref)
expect(mixed?.choices.map(\.key) == ["1", "3"], "the bad choice goes, the others stay in their order")
expect(Answers.title(AskChoice(key: "3", keys: ["3"], label: "Type something.")) == "3. Type something.", "the button text")

// MARK: hidden questions

@MainActor func memoryTests() {
    let memory = AnswerMemory()
    guard let ask else { return expect(false, "no ask") }
    expect(memory.shows(ask), "a new question shows")
    memory.hide(ask.identity)
    expect(!memory.shows(ask), "an answered question hides")
    memory.saw([(ref, row())])
    expect(!memory.shows(ask), "the hub still shows it: it stays hidden")
    memory.saw([])
    expect(!memory.shows(ask), "a missing row is no new question")
    let other = Answers.ask(row(ask: "Another?"), ref: ref)!
    expect(memory.shows(other), "another question of the session shows")
    memory.saw([(ref, row(ask: "Another?"))])
    expect(memory.shows(ask), "after another question, the first one shows again when it comes back")
    memory.hide(ask.identity)
    memory.saw([(ref, row(kind: "done"))])
    expect(memory.shows(ask), "no question: it is forgotten")
    memory.hide(ask.identity)
    memory.saw([(ref, row(choices: [AskChoice(key: "1", keys: ["1"], label: "First", detail: "Changed")]))])
    expect(memory.shows(ask), "other choices: another question")
    // A answered, B came and was hidden, then A's reply came: B stays hidden.
    let order = AnswerMemory()
    let b = Answers.ask(row(ask: "B?"), ref: ref)!
    order.hide(b.identity)
    order.answered(ask.identity)
    expect(!order.shows(b) && order.shows(ask), "a late reply keeps the newer hidden question")
    let ended = AnswerMemory()
    ended.saw([(ref, row(kind: "done"))])
    ended.answered(ask.identity)
    expect(ended.shows(ask), "the list ended it before the reply: the same question can show again")
    ended.saw([(ref, row(ask: "B?"))])
    ended.answered(ask.identity)
    expect(ended.shows(ask), "the list moved to another question before the reply")
    ended.saw([(ref, row(input: nil))])
    ended.answered(ask.identity)
    expect(ended.shows(ask), "the list shows the question without buttons: the reply does not hide the buttons for later")
    expect(!ended.current(ask.identity), "a question without buttons is not this question")
    let fresh = AnswerMemory()
    fresh.answered(ask.identity)
    expect(!fresh.shows(ask), "an answered question hides")

    // A late reply: what the newest list says.
    let late = AnswerMemory()
    expect(late.stillAsks(ask.identity), "no list yet: it still asks")
    late.saw([(ref, row())])
    expect(late.stillAsks(ask.identity), "the same question")
    late.saw([(ref, row(input: nil))])
    expect(late.stillAsks(ask.identity), "a question without buttons: the typed part")
    late.saw([(ref, row(kind: "done"))])
    expect(!late.stillAsks(ask.identity), "the question ended")
    late.saw([(ref, row(ask: "Another?"))])
    expect(!late.stillAsks(ask.identity), "another question came")
    // The same question asked again later: a new start time, so it shows again.
    let again = AnswerMemory()
    let first = Answers.ask(row(since: "2026-12-02T10:00:00Z"), ref: ref)!
    let second = Answers.ask(row(since: "2026-12-02T10:05:00Z"), ref: ref)!
    again.hide(first.identity)
    again.saw([(ref, row(since: "2026-12-02T10:00:00Z"))])
    expect(!again.shows(first), "the same question with the same start time stays hidden")
    again.saw([(ref, row(since: "2026-12-02T10:05:00Z"))])
    expect(again.shows(second), "the same question with a new start time shows again")
    let elsewhere = TerminalRef(hub: ref.hub, id: 8)
    memory.hide(ask.identity)
    expect(memory.shows(Answers.ask(row(), ref: elsewhere)!), "each session has its own")
}
await MainActor.run { memoryTests() }

// MARK: the timeout says that the keys can have gone

// A socket that takes the connection and never answers.
let listener = socket(AF_INET, SOCK_STREAM, 0)
var address = sockaddr_in()
address.sin_family = sa_family_t(AF_INET)
address.sin_addr.s_addr = inet_addr("127.0.0.1")
var size = socklen_t(MemoryLayout<sockaddr_in>.size)
_ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) } }
listen(listener, 4)
_ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &size) } }
let port = UInt16(bigEndian: address.sin_port)
let timedOut = await Answers.send(origin: "http://127.0.0.1:\(port)", terminal: 7, json: ["keys": ["1"]], timeout: 1)
expect(timedOut == Answers.timeoutText, "a timeout says to check the terminal: \(timedOut ?? "nil")")
close(listener)

if failures > 0 {
    print("\(failures) answer test(s) failed")
    exit(1)
}
print("answer tests passed")
