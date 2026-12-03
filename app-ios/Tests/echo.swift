// Tests of the Reader's bubbles: the states, the match with the transcript, and what the store keeps. test.sh builds
// this file as main.swift with ReaderFeed.swift and ReaderEcho.swift.
import Foundation

setvbuf(stdout, nil, _IONBF, 0)
var failures = 0
func expect(_ ok: Bool, _ what: String) {
    if !ok {
        failures += 1
        print("FAIL: \(what)")
    }
}

func user(_ id: Int64, _ text: String) -> ReaderItem { ReaderItem(id: id, kind: .user, text: text) }
let start = Date(timeIntervalSince1970: 1_800_000_000)

// MARK: the match

expect(ReaderEcho.normalized("  fix\tthe\n\n login  ") == "fix the login", "spaces and new lines count as one space")
expect(ReaderEcho.normalized("a\u{1b}b") == "ab", "control characters do not count")
expect(ReaderEcho.normalized("a\u{9b}b\u{85}c") == "abc", "C1 control characters go, as the terminal send drops them")
expect(ReaderEcho.normalized("a\u{9b}b") == String(decoding: TerminalWire.typed("a\u{9b}b"), as: UTF8.self),
       "the bubble text is the text that the terminal got")
expect(ReaderEcho.normalized("line1\r\nline2\rline3") == "line1 line2 line3", "a carriage return is a space")

var sent = Echo(text: "fix the login", after: 10, now: start)
sent.state = .accepted
var old = ReaderEcho.match([sent], rows: [user(9, "fix the login")])
expect(old.left == [sent] && old.delivered.isEmpty, "an older row with the same text is not this text")
var found = ReaderEcho.match([sent], rows: [ReaderItem(id: 11, kind: .assistant, text: "fix the login"),
                                            user(12, "fix  the\nlogin")])
expect(found.left.isEmpty && found.delivered == [12], "a newer prompt with the same text replaces the bubble: \(found)")
expect(ReaderEcho.match([sent], rows: [user(12, "something else")]).left == [sent], "another text does not match")

var twice = Echo(text: "yes", after: 10, now: start)
twice.state = .accepted
var again = Echo(text: "yes", after: 10, now: start.addingTimeInterval(5))
again.state = .accepted
let both = ReaderEcho.match([twice, again], rows: [user(11, "yes")])
expect(both.left == [again] && both.delivered == [11], "one row matches one bubble, the oldest first")
let later = ReaderEcho.match(both.left, rows: [user(13, "yes")])
expect(later.left.isEmpty && later.delivered == [13], "the second row matches the second bubble")

var failed = Echo(text: "deploy", after: 10, now: start)
failed.state = .failed
expect(ReaderEcho.match([failed], rows: [user(11, "deploy")]).left == [failed], "a failed bubble did not go: no match")
let sending = Echo(text: "deploy", after: 10, now: start)
expect(ReaderEcho.match([sending], rows: [user(11, "deploy")]).left == [sending],
       "a bubble still sending does not match: it can fail yet, and then it needs its Retry")
let unknown = Echo(text: "deploy", after: nil, now: start)
expect(ReaderEcho.match([unknown], rows: [user(11, "deploy")]).left == [unknown], "no place in the transcript yet: no match")

// MARK: the states

expect(ReaderEcho.note(sent, now: start.addingTimeInterval(60)) == nil, "no note in the first two minutes")
expect(ReaderEcho.note(sent, now: start.addingTimeInterval(121)) == "Queued: the agent reads it after its current step",
       "after two minutes with one tick, the bubble says that the agent queued it")
expect(ReaderEcho.note(sending, now: start.addingTimeInterval(600)) == nil
       && ReaderEcho.note(failed, now: start.addingTimeInterval(600)) == nil, "the note is only for an accepted text")

let restored = ReaderEcho.restored([sending, sent, Echo(text: "old", after: 1, now: start.addingTimeInterval(-90_000))],
                                   now: start.addingTimeInterval(10))
expect(restored.map(\.state) == [.failed, .accepted], "after a restart: a send that did not end failed, and old ones go")

// MARK: the store

@MainActor func storeTests() {
    let defaults = UserDefaults(suiteName: "echo-tests-\(UUID().uuidString)")!
    let store = EchoStore(defaults: defaults, now: start)
    let key = EchoStore.key(hub: "http://127.0.0.1:8787", terminal: 7)
    let first = store.add("hello", key: key, after: nil, now: start)
    store.mark(first, key: key, .accepted)
    let second = store.add("deploy", key: key, after: 20, now: start)
    expect(store.echoes[key]?.map(\.state) == [.accepted, .sending], "two bubbles at once, in their order")
    expect(store.echoes[EchoStore.key(hub: "http://127.0.0.1:8787", terminal: 8)] == nil, "each terminal has its own")

    // The Reader's first page: older than the bubble sent before it, also with the same text.
    store.read([user(19, "hello"), user(20, "deploy")], key: key, before: 20, firstPage: true)
    expect(store.echoes[key]?.count == 2 && store.echoes[key]?.first?.after == 20, "the first page is older than the bubbles")
    // The hub takes "deploy": the rows that the Reader read before are older, so no match yet.
    store.mark(second, key: key, .accepted)
    expect(store.echoes[key]?.count == 2, "accepted, but no newer row yet")
    store.read([user(21, "deploy"), user(22, "hello")], key: key, before: 20, firstPage: false)
    expect(store.echoes[key]?.isEmpty == true && store.delivered[key] == [21, 22], "both rows came: no bubble, two ticks")

    let early = store.add("sent from the terminal view", key: key, after: nil, now: start)
    store.mark(early, key: key, .accepted)
    let other = EchoStore(defaults: UserDefaults(suiteName: "echo-tests-\(UUID().uuidString)")!, now: start)
    let key2 = EchoStore.key(hub: "h", terminal: 9)
    let came = other.add("sent from the terminal view", key: key2, after: nil, now: start)
    other.mark(came, key: key2, .accepted)
    other.read([user(30, "sent from the terminal view"), user(31, "an older prompt? no, a newer one")], key: key2,
               before: 31, firstPage: true)
    expect(other.echoes[key2]?.count == 1, "the first page's newest prompt is another text: the bubble waits")
    let third2 = other.add("x", key: key2, after: nil, now: start)
    other.remove(third2, key: key2)
    store.read([user(40, "sent from the terminal view")], key: key, before: 40, firstPage: true)
    expect(store.echoes[key]?.isEmpty == true && store.delivered[key]?.contains(40) == true,
           "a text that reached the transcript before the Reader opened matches the first page's newest prompt")

    let third = store.add("retry me", key: key, after: 22, now: start)
    store.mark(third, key: key, .failed)
    store.retry(third, key: key, after: 41, now: start.addingTimeInterval(300))
    let retried = store.echoes[key]?.last
    expect(retried?.state == .sending && retried?.after == 41 && retried?.sentAt == start.addingTimeInterval(300),
           "Retry is a new send: new time, new place")
    expect(ReaderEcho.note(Echo(text: "x", after: 1, now: start.addingTimeInterval(300)), now: start.addingTimeInterval(310)) == nil,
           "so no Queued note at once")
    store.mark(third, key: key, .failed)
    let again = EchoStore(defaults: defaults, now: start.addingTimeInterval(30))
    expect(again.echoes[key]?.map(\.text) == ["retry me"] && again.echoes[key]?.first?.state == .failed,
           "the bubbles stay after a restart of the app")
    again.remove(third, key: key)
    expect(EchoStore(defaults: defaults, now: start).echoes[key] == nil, "a removed bubble is gone for good")
    _ = second

    // Two texts sent before the Reader opened, both on its first page: both match, no bubble stays.
    let key3 = EchoStore.key(hub: "h", terminal: 10)
    for text in ["first", "second"] { other.mark(other.add(text, key: key3, after: nil, now: start), key: key3, .accepted) }
    other.read([user(38, "older"), user(40, "first"), user(42, "second")], key: key3, before: 42, firstPage: true)
    expect(other.echoes[key3]?.isEmpty == true && other.delivered[key3] == [40, 42], "two early texts both match the first page")

    // Two "yes" sent before the Reader, and only the first came: the oldest bubble takes the row.
    let key5 = EchoStore.key(hub: "h", terminal: 12)
    let oldest = other.add("yes", key: key5, after: nil, now: start)
    other.mark(oldest, key: key5, .accepted)
    let newer = other.add("yes", key: key5, after: nil, now: start)
    other.mark(newer, key: key5, .accepted)
    other.read([user(38, "deploy"), user(40, "yes")], key: key5, before: 40, firstPage: true)
    expect(other.echoes[key5]?.map(\.id) == [newer] && other.echoes[key5]?.first?.after == 40,
           "the oldest bubble matches the first page, the newer one waits")
    // Three sent, two came: the first two match, the third waits.
    let key6 = EchoStore.key(hub: "h", terminal: 13)
    for text in ["a", "b", "c"] { other.mark(other.add(text, key: key6, after: nil, now: start), key: key6, .accepted) }
    other.read([user(50, "a"), user(51, "b")], key: key6, before: 51, firstPage: true)
    expect(other.echoes[key6]?.map(\.text) == ["c"] && other.delivered[key6] == [50, 51], "the oldest run matches in order")

    // "yes" sent before the first page, with an old "yes" as the page's last prompt: the old row does not take the
    // bubble while it sends. A failed send keeps it, with its Retry.
    let key7 = EchoStore.key(hub: "h", terminal: 14)
    let oldYes = other.add("yes", key: key7, after: nil, now: start)
    other.read([user(60, "yes")], key: key7, before: 60, firstPage: true)
    expect(other.echoes[key7]?.map(\.id) == [oldYes] && other.echoes[key7]?.first?.after == nil, "an old row does not take a sending bubble")
    other.mark(oldYes, key: key7, .failed)
    expect(other.echoes[key7]?.first?.state == .failed, "the failed bubble stays, with Retry")
    // The row came while the text went: the hub's answer matches it then.
    let fast = other.add("go", key: key7, after: 60, now: start)
    other.read([user(61, "go")], key: key7, before: 60, firstPage: false)
    expect(other.echoes[key7]?.contains { $0.id == fast } == true, "still sending: no match yet")
    other.mark(fast, key: key7, .accepted)
    expect(other.echoes[key7]?.contains { $0.id == fast } == false && other.delivered[key7]?.contains(61) == true,
           "accepted: the row that came while it went matches")
    // A row that another bubble took is not taken again.
    let one = other.add("same", key: key7, after: 61, now: start)
    other.mark(one, key: key7, .accepted)
    let two = other.add("same", key: key7, after: 61, now: start)
    other.read([user(62, "same")], key: key7, before: 61, firstPage: false)
    other.mark(two, key: key7, .accepted)
    expect(other.echoes[key7]?.contains { $0.id == two } == true, "one row, one bubble")
    other.read([user(62, "same")], key: key7, before: 62, firstPage: true)
    expect(other.echoes[key7]?.contains { $0.id == two } == true, "a reload does not give the taken row to another bubble")

    // Sent before the Reader, and its row is on the first page while it still sends: it matches when the hub takes it.
    let key8 = EchoStore.key(hub: "h", terminal: 15)
    let quick = other.add("hi", key: key8, after: nil, now: start)
    other.read([user(69, "older"), user(70, "hi")], key: key8, before: 70, firstPage: true)
    expect(other.echoes[key8]?.map(\.id) == [quick], "still sending: it waits")
    other.mark(quick, key: key8, .accepted)
    expect(other.echoes[key8]?.isEmpty == true && other.delivered[key8] == [70], "accepted: the first-page row matches")

    // Sent before the Reader; its row came, then another prompt, before the hub took it.
    let key10 = EchoStore.key(hub: "h", terminal: 17)
    let slow = other.add("hi", key: key10, after: nil, now: start)
    other.read([user(5, "hi")], key: key10, before: 5, firstPage: true)
    other.read([user(11, "hi"), user(12, "other")], key: key10, before: 5, firstPage: false)
    other.mark(slow, key: key10, .accepted)
    expect(other.echoes[key10]?.isEmpty == true && other.delivered[key10] == [11], "the newest same-text prompt matches")

    // Two early bubbles, the second taken first: the first still finds its row.
    let key11 = EchoStore.key(hub: "h", terminal: 18)
    let e1 = other.add("a", key: key11, after: nil, now: start)
    let e2 = other.add("b", key: key11, after: nil, now: start)
    other.mark(e2, key: key11, .accepted)
    other.read([user(50, "a"), user(51, "b")], key: key11, before: 51, firstPage: true)
    other.mark(e1, key: key11, .accepted)
    expect(other.echoes[key11]?.isEmpty == true && other.delivered[key11] == [50, 51], "out of order: both match")

    // Two early "yes", one row: the second waits after that row, also after a restart.
    let key12 = EchoStore.key(hub: "h", terminal: 19)
    let y1 = other.add("yes", key: key12, after: nil, now: start)
    let y2 = other.add("yes", key: key12, after: nil, now: start)
    other.read([user(60, "yes")], key: key12, before: 60, firstPage: true)
    other.mark(y1, key: key12, .accepted)
    other.mark(y2, key: key12, .accepted)
    expect(other.echoes[key12]?.map(\.id) == [y2] && other.echoes[key12]?.first?.after == 60, "the taken row places no other bubble")

    // Two early bubbles: the first accepted, the second still sends when the first page shows both.
    let key13 = EchoStore.key(hub: "h", terminal: 20)
    let a1 = other.add("a", key: key13, after: nil, now: start)
    let b1 = other.add("b", key: key13, after: nil, now: start)
    other.mark(a1, key: key13, .accepted)
    other.read([user(50, "a"), user(51, "b")], key: key13, before: 51, firstPage: true)
    expect(other.echoes[key13]?.map(\.id) == [b1] && other.delivered[key13] == [50], "the accepted one matches, the sending one waits")
    other.mark(b1, key: key13, .accepted)
    expect(other.echoes[key13]?.isEmpty == true && other.delivered[key13] == [50, 51], "then the second matches too")

    // An old "yes" with other prompts after it on the first page is not the bubble's row.
    let key14 = EchoStore.key(hub: "h", terminal: 21)
    let late = other.add("yes", key: key14, after: nil, now: start)
    other.read([user(1, "yes"), user(2, "fix"), user(3, "deploy")], key: key14, before: 3, firstPage: true)
    other.mark(late, key: key14, .accepted)
    expect(other.echoes[key14]?.map(\.id) == [late] && other.echoes[key14]?.first?.after == 3 && other.delivered[key14] == nil,
           "an older same-text prompt does not take it: it waits after the page")

    // Two early "yes", one row after the first page: the second waits after that row, also after a restart.
    let key15 = EchoStore.key(hub: "h", terminal: 22)
    let w1 = other.add("yes", key: key15, after: nil, now: start)
    let w2 = other.add("yes", key: key15, after: nil, now: start)
    other.read([user(5, "other")], key: key15, before: 5, firstPage: true)
    other.read([user(10, "yes")], key: key15, before: 5, firstPage: false)
    other.mark(w1, key: key15, .accepted)
    other.mark(w2, key: key15, .accepted)
    expect(other.echoes[key15]?.map(\.id) == [w2] && other.echoes[key15]?.first?.after == 10,
           "a taken row still counts as read")

    // The Reader closed and opened again; a text sent before it loads is newer than the rows read before.
    let key16 = EchoStore.key(hub: "h", terminal: 23)
    other.read([user(30, "yes")], key: key16, before: 30, firstPage: true)
    let reopened = other.add("yes", key: key16, after: nil, now: start)
    expect(other.echoes[key16]?.first?.after == 30, "the rows read before give its place")
    other.mark(reopened, key: key16, .accepted)
    expect(other.echoes[key16]?.map(\.id) == [reopened] && other.delivered[key16] == nil, "the old row does not take it")

    // Only later pages read (no first page): an accepted bubble with a place still matches.
    let key17 = EchoStore.key(hub: "h", terminal: 24)
    let placedGo = other.add("go", key: key17, after: 60, now: start)
    other.read([user(61, "go")], key: key17, before: 60, firstPage: false)
    other.mark(placedGo, key: key17, .accepted)
    expect(other.echoes[key17]?.isEmpty == true && other.delivered[key17] == [61], "it matches without a first page")

    // A reload while an early bubble still sends: its row after the first page still matches.
    let key18 = EchoStore.key(hub: "h", terminal: 25)
    let slow2 = other.add("hi", key: key18, after: nil, now: start)
    other.read([user(5, "old")], key: key18, before: 5, firstPage: true)
    other.read([user(10, "hi"), user(11, "other")], key: key18, before: 5, firstPage: false)
    other.read([user(5, "old"), user(10, "hi"), user(11, "other")], key: key18, before: 11, firstPage: true)
    other.mark(slow2, key: key18, .accepted)
    expect(other.echoes[key18]?.isEmpty == true && other.delivered[key18] == [10], "a reload keeps the first page's end")

    // An early bubble takes the oldest later row, not a newer bubble's row.
    let key19 = EchoStore.key(hub: "h", terminal: 26)
    let early1 = other.add("yes", key: key19, after: nil, now: start)
    other.read([user(5, "other")], key: key19, before: 5, firstPage: true)
    other.read([user(10, "yes")], key: key19, before: 5, firstPage: false)
    let early2 = other.add("yes", key: key19, after: 10, now: start)
    other.read([user(11, "yes")], key: key19, before: 10, firstPage: false)
    other.mark(early1, key: key19, .accepted)
    other.mark(early2, key: key19, .accepted)
    expect(other.echoes[key19]?.isEmpty == true && other.delivered[key19] == [10, 11], "each bubble takes its own row")

    // The older bubble still sends and is not in the transcript yet: the newer accepted one matches its row.
    let key20 = EchoStore.key(hub: "h", terminal: 27)
    let slowA = other.add("a", key: key20, after: nil, now: start)
    let fastB = other.add("b", key: key20, after: nil, now: start)
    other.read([user(50, "b")], key: key20, before: 50, firstPage: true)
    other.mark(fastB, key: key20, .accepted)
    expect(other.echoes[key20]?.map(\.id) == [slowA] && other.delivered[key20] == [50], "a sending bubble is skipped")

    // No first page read, only newer rows: a bubble without a place still finds its row.
    let key21 = EchoStore.key(hub: "h", terminal: 28)
    let noPage = other.add("go", key: key21, after: nil, now: start)
    other.read([user(61, "go")], key: key21, before: 60, firstPage: false)
    other.mark(noPage, key: key21, .accepted)
    expect(other.echoes[key21]?.isEmpty == true && other.delivered[key21] == [61], "the first read gives the page end")

    // Two "yes": the first still sends, the second is accepted. The row goes to the accepted one; then the first fails.
    let key22 = EchoStore.key(hub: "h", terminal: 29)
    let firstYes = other.add("yes", key: key22, after: nil, now: start)
    let secondYes = other.add("yes", key: key22, after: nil, now: start)
    other.mark(secondYes, key: key22, .accepted)
    other.read([user(50, "yes")], key: key22, before: 50, firstPage: true)
    other.mark(firstYes, key: key22, .failed)
    expect(other.echoes[key22]?.map(\.id) == [firstYes] && other.delivered[key22] == [50], "the accepted one takes the row")
    // "a" sends, then an accepted "a" and "b": both accepted ones match.
    let key23 = EchoStore.key(hub: "h", terminal: 30)
    let sendingA = other.add("a", key: key23, after: nil, now: start)
    for text in ["a", "b"] { other.mark(other.add(text, key: key23, after: nil, now: start), key: key23, .accepted) }
    other.read([user(50, "a"), user(51, "b")], key: key23, before: 51, firstPage: true)
    expect(other.echoes[key23]?.map(\.id) == [sendingA] && other.delivered[key23] == [50, 51], "the skip finds the longer run")

    // Pages that overlap: each prompt once, oldest first.
    let key9 = EchoStore.key(hub: "h", terminal: 16)
    let z = other.add("z", key: key9, after: 77, now: start)
    other.read([user(80, "z")], key: key9, before: 79, firstPage: false)
    other.read([user(78, "z"), user(80, "z")], key: key9, before: 80, firstPage: true)
    other.mark(z, key: key9, .accepted)
    expect(other.delivered[key9] == [78], "the oldest matching row after the send")

    // A retried bubble goes last: the next same-text row is the older waiting bubble's.
    let key4 = EchoStore.key(hub: "h", terminal: 11)
    let failed = other.add("yes", key: key4, after: 5, now: start)
    other.mark(failed, key: key4, .failed)
    let waiting = other.add("yes", key: key4, after: 10, now: start)
    other.mark(waiting, key: key4, .accepted)
    other.retry(failed, key: key4, after: 12, now: start)
    expect(other.echoes[key4]?.map(\.id) == [waiting, failed], "Retry moves the bubble to the end")
    other.read([user(13, "yes")], key: key4, before: 12, firstPage: false)
    expect(other.echoes[key4]?.map(\.id) == [failed], "the older waiting bubble takes the row")
}

await MainActor.run { storeTests() }

if failures > 0 {
    print("\(failures) echo test(s) failed")
    exit(1)
}
print("echo tests passed")
