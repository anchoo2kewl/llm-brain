// Tests of the native terminal's stream and scroll rules: the frames, the send rules, the reconnect, the wheel
// rule and the glide. test.sh builds this file as main.swift with TerminalWire.swift, TerminalLink.swift and core.
import Foundation

setvbuf(stdout, nil, _IONBF, 0) // a crash must not lose the lines before it
var failures = 0
func expect(_ ok: Bool, _ what: String) {
    if !ok {
        failures += 1
        print("FAIL: \(what)")
    }
}

// MARK: frames

expect(TerminalWire.socketURL(origin: "http://127.0.0.1:8787", id: 7, cols: 80, rows: 24)?.absoluteString
       == "ws://127.0.0.1:8787/terminals/7/ws?cols=80&rows=24", "an http hub gives a ws URL with the size")
expect(TerminalWire.socketURL(origin: "https://hub.tail1.ts.net", id: 12, cols: 1, rows: 2)?.absoluteString
       == "wss://hub.tail1.ts.net/terminals/12/ws?cols=1&rows=2", "an https hub gives a wss URL")
expect(TerminalWire.socketURL(origin: "ftp://x", id: 1, cols: 1, rows: 1) == nil, "no socket for another scheme")
expect(TerminalWire.resizeFrame(cols: 100, rows: 30) == #"{"t":"resize","cols":100,"rows":30}"#,
       "the resize frame is the one brain-attach sends")

func text(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }
expect(text(TerminalWire.typed("ls -la")) == "ls -la", "a short text goes as it is")
expect(TerminalWire.typed("").isEmpty && TerminalWire.typed("\u{1b}\u{7f}").isEmpty, "only control characters: nothing")
expect(text(TerminalWire.typed("a\u{1b}[201~b\tc")) == "a[201~b\tc", "Escape goes, so a text cannot end the paste")
expect(text(TerminalWire.typed("one\r\ntwo\rthree")) == "\u{1b}[200~one\rtwo\rthree\u{1b}[201~",
       "many lines go as one paste, with each new line as a return")
let long = String(repeating: "x", count: 201)
expect(text(TerminalWire.typed(long)) == "\u{1b}[200~" + long + "\u{1b}[201~", "a text over 200 characters is a paste")
expect(text(TerminalWire.typed(String(repeating: "x", count: 200))) == String(repeating: "x", count: 200),
       "200 characters are not a paste")
expect(TerminalWire.typed("é") == Array("é".utf8) && TerminalWire.typed("\u{85}x") == Array("x".utf8),
       "text is UTF-8, and C1 controls go")
expect(TerminalWire.keys["stab"] == Array("\u{1b}[Z".utf8) && TerminalWire.keys["ctrlc"] == [3]
       && TerminalWire.keys.count == 10, "the key row's keys")

// MARK: the scroll rule

var wheel = WheelScroll()
// A row of 20 points: one report is 100 points of finger move.
expect(wheel.reports(moved: 60, rowHeight: 20) == 0, "a short move sends no report")
expect(wheel.reports(moved: 60, rowHeight: 20) == 1, "the moves add up to one report up (older text)")
expect(abs(wheel.rest - 20) < 1e-9, "the part of a report that is left waits")
expect(wheel.reports(moved: -320, rowHeight: 20) == -3, "a move up sends reports down")
expect(abs(wheel.rest + 0) < 1e-9 || abs(wheel.rest) < 100, "the rest stays below one report")
wheel.reset()
expect(wheel.reports(moved: 1000, rowHeight: 0) == 200, "a row height of 0 counts as 1 point")

var glide = Glide(speed: 2000)
var travelled = 0.0
for _ in 0..<1200 where !glide.done { travelled += glide.advance(seconds: 1.0 / 120) }
// UIKit's normal deceleration: a flick at v points per second travels about v * 0.499 points.
expect(abs(travelled - 2000 * 0.998 / (1 - 0.998) / 1000) < 25, "a glide travels as far as a UIKit scroll view (\(travelled))")
expect(glide.done, "a glide stops")
var late = Glide(speed: 1000)
let jump = late.advance(seconds: 3)
expect(jump < 50 && jump > 0, "a frame that comes late moves 50 ms at most (\(jump))")
var at60 = Glide(speed: 1000), at120 = Glide(speed: 1000)
var d60 = 0.0, d120 = 0.0
for _ in 0..<30 { d60 += at60.advance(seconds: 1.0 / 60) }
for _ in 0..<60 { d120 += at120.advance(seconds: 1.0 / 120) }
expect(abs(d60 - d120) < 0.01, "the glide is the same at 60 and 120 frames a second")

var meter = ScrollMeter()
for i in 0..<100 { meter.frame(interval: i == 99 ? 0.05 : 1.0 / 120) }
for ms in [10.0, 20, 30, 40, 50] { meter.latency(ms / 1000) }
expect(meter.late(frameRate: 120) == 1, "one frame is late")
expect(ScrollMeter.percentile(meter.latencies, 0.5) == 0.03, "the median latency")
expect(meter.summary(frameRate: 120).hasPrefix("frame p50 8.3 ms p95 8.3 ms, 1 late of 100 · latency p50 30.0 ms"),
       "the summary line: \(meter.summary(frameRate: 120))")
let page = ScrollMeter(page: #"{"frames":[0.008,0.009,0.02],"latencies":[0.05]}"#)
expect(page?.frames.count == 3 && page?.late(frameRate: 120) == 1 && page?.latencies == [0.05],
       "the web terminal's samples give the same meter")
expect(ScrollMeter(page: "") == nil, "no samples from the page: no meter")
for _ in 0..<(ScrollMeter.limit + 10) { meter.frame(interval: 0.01) }
expect(meter.frames.count == ScrollMeter.limit, "the meter keeps the last samples only")

// MARK: when the native terminal may connect

var known = RouteGate(start: "http://127.0.0.1:8787", addresses: 2)
expect(known.want(), "a known address: connect at once")
var single = RouteGate(start: nil, addresses: 1)
expect(single.want(), "a hub with one address: connect at once")
var unknown = RouteGate(start: nil, addresses: 2)
expect(!unknown.want(), "more addresses and none known: wait for the address check")
expect(!unknown.checked(found: false), "no address answered as this hub: do not connect")
expect(unknown.checked(found: true), "the check found the hub: connect now")
expect(!unknown.checked(found: true), "a later check does not connect again")
let pending = RouteGate(start: nil, addresses: 2)
expect(!pending.webMayLoad(native: true), "a native session's web view waits for the address check too")
expect(pending.webMayLoad(native: false), "hub pages without a native terminal load as before")
expect(RouteGate(start: "http://127.0.0.1:8787", addresses: 2).webMayLoad(native: true), "a known address: the page loads")
expect(!RouteGate.showsPageHistory(nativeOnScreen: true) && RouteGate.showsPageHistory(nativeOnScreen: false),
       "More > Back only when the web view is on the screen")
var texts = RouteGate(start: nil, addresses: 2)
_ = (texts.want(), texts.beginCheck())
texts.rest()
expect(texts.checking && !texts.checked(found: true) && texts.known && !texts.mayConnect, "the Text page: the check ends, the terminal stays closed")
var closed = RouteGate(start: nil, addresses: 2)
expect(!closed.want(), "the screen waits for the check")
closed.leave()
expect(!closed.checked(found: true), "a check that ends after the screen closed does not connect")
expect(closed.known && !closed.mayConnect, "nor does a Reload or a return from All terminal buttons")
var shown = RouteGate(start: "http://127.0.0.1:8787", addresses: 2)
expect(!shown.mayConnect && shown.want() && shown.mayConnect, "a screen that shows the terminal may connect")
shown.leave()
expect(!shown.mayConnect, "until it closes")
var probing = RouteGate(start: nil, addresses: 2)
expect(probing.beginCheck() && !probing.beginCheck(), "one address check at a time")
probing.leave()
expect(probing.beginCheck(), "a screen that closed and came back at once starts a new check")
probing.endCheck()
expect(probing.beginCheck(), "a check that ended lets the next one start")
var unwanted = RouteGate(start: nil, addresses: 2)
expect(!unwanted.needsCheck, "no new check for a screen that does not want the terminal")
var back = RouteGate(start: nil, addresses: 2)
expect(back.beginCheck(), "the first check starts with the screen")
expect(!back.want() && !back.needsCheck, "the screen waits for that check")
back.leave()
expect(!back.want() && back.needsCheck, "closed during the check and back: a new check must start")
expect(back.beginCheck() && !back.needsCheck, "and while it runs, no other")
expect(back.checked(found: true), "the new check connects the screen that came back")
let terminalPage = URL(string: "http://127.0.0.1:8787/terminals/7?view=term")
expect(RouteGate.returnsInHistory(to: terminalPage, origin: "http://127.0.0.1:8787"),
       "the terminal page of the address in use comes back from the history")
expect(!RouteGate.returnsInHistory(to: terminalPage, origin: "http://100.64.0.9:8787"),
       "after a move to another address, the page loads again there")
expect(!RouteGate.returnsInHistory(to: URL(string: "about:blank"), origin: "http://127.0.0.1:8787")
       && !RouteGate.returnsInHistory(to: nil, origin: "http://127.0.0.1:8787"), "never a blank page or none")
var early = RouteGate(start: nil, addresses: 3)
expect(!early.checked(found: true) && early.want(), "a check before the screen: connect when it wants the terminal")

// MARK: the link, with a fake socket

final class FakeSocket: TerminalSocket, @unchecked Sendable {
    let request: URLRequest
    var sent: [URLSessionWebSocketTask.Message] = []
    var closeCode: URLSessionWebSocketTask.CloseCode = .invalid
    var closeReason: Data?
    var pingsAnswered = true
    var sendsFail = false
    private var inbox: [URLSessionWebSocketTask.Message] = []
    private var waiting: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?
    private var closed = false

    init(_ request: URLRequest) { self.request = request }
    func resume() {}
    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        sent.append(message)
        completionHandler(sendsFail ? URLError(.networkConnectionLost) : nil)
    }
    func receive() async throws -> URLSessionWebSocketTask.Message {
        if !inbox.isEmpty { return inbox.removeFirst() }
        if closed { throw URLError(.networkConnectionLost) }
        return try await withCheckedThrowingContinuation { waiting = $0 }
    }
    func sendPing(pongReceiveHandler: @escaping @Sendable (Error?) -> Void) {
        if pingsAnswered { pongReceiveHandler(nil) }
    }
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        close(code: closeCode.rawValue, reason: "")
    }
    /// The hub sends a frame.
    func deliver(_ message: URLSessionWebSocketTask.Message) {
        if let waiting {
            self.waiting = nil
            waiting.resume(returning: message)
        } else { inbox.append(message) }
    }
    /// The hub closes the connection.
    func close(code: Int, reason: String) {
        if closed { return }
        closed = true
        closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .invalid
        closeReason = Data(reason.utf8)
        waiting?.resume(throwing: URLError(.networkConnectionLost))
        waiting = nil
    }
    var sentBytes: [[UInt8]] { sent.compactMap { if case .data(let d) = $0 { return Array(d) } else { return nil } } }
    var sentText: [String] { sent.compactMap { if case .string(let s) = $0 { return s } else { return nil } } }
}

func settle(_ seconds: Double = 0.03) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

@MainActor func linkTests() async {
    var sockets: [FakeSocket] = []
    var hubStatus: TerminalStatus? = TerminalStatus(status: "live", hostLive: true)
    var timing = TerminalLink.Timing()
    (timing.enter, timing.reply, timing.ping, timing.resize) = (0.2, 1, 10, 0.05)
    let link = TerminalLink(id: 5, host: "studio", origin: { "http://127.0.0.1:8787" },
                            dial: { request in
                                let socket = FakeSocket(request)
                                sockets.append(socket)
                                return socket
                            },
                            status: { _, _ in hubStatus }, timing: timing)
    var screen: [UInt8] = []
    link.output = { screen += $0 }

    link.start()
    await settle()
    expect(sockets.isEmpty, "no connection before the view has a size")
    link.resize(cols: 90, rows: 30)
    await settle()
    expect(sockets.count == 1 && sockets[0].request.url?.absoluteString == "ws://127.0.0.1:8787/terminals/5/ws?cols=90&rows=30",
           "the first size opens the socket with that size")
    expect(!link.isUp && !link.press("enter"), "keys wait for the first frame")
    sockets[0].deliver(.data(Data("hello".utf8)))
    await settle()
    expect(link.isUp && text(screen) == "hello", "the first frame shows the terminal as up, and its bytes go to the view")
    expect(sockets[0].sentText == [TerminalWire.resizeFrame(cols: 90, rows: 30)], "the size goes again when the link is up")

    // Text, then Enter a moment later.
    let sent = await link.send("ls")
    expect(sent && sockets[0].sentBytes == [Array("ls".utf8), [13]], "a text goes, then its Enter")
    // Escape cancels the Enter of a text that is still on its way.
    async let cancelled = link.send("rm -rf build")
    await settle(0.05)
    expect(await link.send("two") == false, "one text at a time")
    expect(link.press("esc"), "Escape goes")
    expect(await cancelled == false, "a text whose Enter Escape cancelled is not sent")
    expect(sockets[0].sentBytes.suffix(2) == [Array("rm -rf build".utf8), [0x1b]], "no Enter after Escape")
    // Escape typed in the terminal view itself also cancels the Enter.
    sockets[0].deliver(.data(Data("echo".utf8)))
    async let typedOver = link.send("make deploy")
    await settle(0.05)
    link.type(ArraySlice([0x1b]))
    expect(await typedOver == false, "Escape typed in the view cancels the Enter")
    expect(sockets[0].sentBytes.suffix(2) == [Array("make deploy".utf8), [0x1b]], "no Enter after the typed Escape")
    async let interrupted = link.send("sleep 9")
    await settle(0.05)
    link.type(ArraySlice([0x03]))
    expect(await interrupted == false && sockets[0].sentBytes.last == [0x03], "Ctrl-C typed in the view cancels the Enter")
    expect(link.type(ArraySlice([0x61])), "the connection accepted the key")
    expect(sockets[0].sentBytes.last == [0x61], "the terminal view's own bytes go")
    sockets[0].deliver(.data(Data("echo".utf8))) // the terminal answers the texts, so the reply check is content

    // Resizes while the keyboard moves become one frame.
    link.resize(cols: 80, rows: 20)
    link.resize(cols: 80, rows: 12)
    await settle(0.4)
    expect(sockets[0].sentText.suffix(1) == [TerminalWire.resizeFrame(cols: 80, rows: 12)]
           && sockets[0].sentText.count == 2, "many sizes in a short time become one resize frame")

    // A send without an answer means a dead connection: the link connects again.
    let before = sockets.count
    expect(link.press("enter"), "Enter goes")
    await settle(1.4)
    expect(sockets.count == before + 1, "a send without an answer reconnects")
    expect(sockets.last?.request.url?.query == "cols=80&rows=12", "a new connection has the latest size")
    sockets.last?.deliver(.data(Data("again".utf8)))
    await settle()
    expect(link.isUp && text(screen).hasSuffix("again"), "the new connection is up")

    // The hub ends the terminal.
    hubStatus = TerminalStatus(status: "exited")
    sockets.last?.close(code: 4000, reason: "the terminal exited")
    await settle()
    expect(link.state == .ended("the terminal exited"), "an ended terminal shows the hub's reason: \(link.state)")
    let count = sockets.count
    await settle(0.3)
    expect(sockets.count == count, "an ended terminal does not reconnect")

    // Reload starts it again.
    hubStatus = TerminalStatus(status: "live", hostLive: true)
    link.restart()
    await settle()
    expect(sockets.count == count + 1, "restart connects again")
    link.stop()
    await settle()
    expect(!link.press("enter"), "a stopped link sends nothing")
}

await linkTests()

// The keep-alive: an unanswered ping drops the connection.
@MainActor func pingTest() async {
    var sockets: [FakeSocket] = []
    var timing = TerminalLink.Timing()
    timing.ping = 0.1
    let link = TerminalLink(id: 1, host: "h", origin: { "http://127.0.0.1:1" },
                            dial: { request in
                                let socket = FakeSocket(request)
                                socket.pingsAnswered = sockets.count > 0
                                sockets.append(socket)
                                return socket
                            },
                            status: { _, _ in TerminalStatus(status: "live", hostLive: true) }, timing: timing)
    link.resize(cols: 10, rows: 5)
    link.start()
    await settle()
    sockets[0].deliver(.data(Data("x".utf8)))
    // Two pings, then the quick reconnect after a drop (Wire.afterClose: 0.2 s).
    await settle(0.8)
    expect(sockets.count == 2, "an unanswered ping reconnects (\(sockets.count) connections)")
    guard sockets.count == 2 else { return link.stop() }
    sockets[1].deliver(.data(Data("y".utf8)))
    await settle(0.2)
    expect(sockets.count == 2, "answered pings keep the connection")
    expect(link.isUp, "the link is up")
    link.stop()
    link.start()
    expect(!link.isUp && !link.press("enter"), "a link that starts again waits for its first frame")
    link.stop()
}

await pingTest()

// A send that the socket refuses keeps the text in the box. A reconnect during a retry wait connects at once.
@MainActor func failTest() async {
    var sockets: [FakeSocket] = []
    var drops = 0
    var timing = TerminalLink.Timing()
    timing.enter = 0.02
    let link = TerminalLink(id: 2, host: "h", origin: { "http://127.0.0.1:1" },
                            dial: { request in
                                let socket = FakeSocket(request)
                                sockets.append(socket)
                                return socket
                            },
                            // No answer: the hub is unreachable, so the link waits 1 s and more between tries.
                            status: { _, _ in nil }, timing: timing)
    link.dropped = { drops += 1 }
    link.resize(cols: 10, rows: 5)
    link.start()
    await settle()
    sockets[0].deliver(.data(Data("x".utf8)))
    await settle()
    sockets[0].sendsFail = true
    expect(await link.send("hello") == false, "a text whose Enter the socket refused is not sent")
    expect(await link.send("") == false, "an Enter the socket refused is not sent")
    sockets[0].close(code: 1006, reason: "")
    await settle(1.3) // with no status from the hub, the first retry waits 1 s
    expect(drops == 1 && sockets.count == 2, "a drop is reported, for the address check")
    sockets.last?.close(code: 1006, reason: "") // this retry fails too; now the wait is 1 s
    await settle()
    let count = sockets.count
    link.reconnect()
    await settle()
    expect(sockets.count == count + 1, "a reconnect during the wait connects at once")
    link.stop()
    await settle()
    expect(drops == 2, "stop is not a drop (\(drops))")

    // An address that is not valid ends the link, and a later start can try again.
    var address = "ftp://nowhere"
    let bad = TerminalLink(id: 3, host: "h", origin: { address }, dial: { FakeSocket($0) }, status: { _, _ in nil })
    bad.resize(cols: 10, rows: 5)
    bad.start()
    await settle()
    expect(bad.state == .ended("The hub address is not valid."), "a bad address ends the link")
    address = "http://127.0.0.1:1"
    bad.start()
    await settle()
    expect(bad.state != .ended("The hub address is not valid."), "a start after the end tries again")
    bad.stop()
}

await failTest()

if failures > 0 {
    print("\(failures) terminal test(s) failed")
    exit(1)
}
print("terminal tests passed")
