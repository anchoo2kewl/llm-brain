// Checks the link rules and the saved hub list. Run app-ios/test.sh (it needs only the Swift compiler).
import CryptoKit
import Foundation

var failures = 0
func expect(_ ok: Bool, _ what: String) {
    if !ok { failures += 1; print("FAIL: \(what)") }
}

expect(LinkPolicy.cancelled(NSError(domain: "WebKitErrorDomain", code: 102)), "a cancelled link is not a network failure")
expect(!LinkPolicy.cancelled(NSError(domain: "other", code: 102)), "unrelated errors still fail")
let deviceLink = "https://example.awsapps.com/start/#/device?user_code=TEST-CODE"
expect(ReaderLinks.recent("Open https://example.test/ok " + "now").first?.path == "/ok", "preserve a space before a soft wrap")
let sessionURLs = ReaderLinks.recent("https://example.test/a?x=1&y=2\n\(deviceLink)\n\(deviceLink)\nfile:///tmp/a https://a@bad.test")
expect(sessionURLs.map(\.absoluteString) == [deviceLink, "https://example.test/a?x=1&y=2"], "recent web links preserve fragments and reject credentials")
expect(ReaderLinks.recent((0..<30).map { "https://example.test/\($0)" }.joined(separator: "\n")).count == 20, "bound session links")

let hub = "http://100.64.0.1:8787"
for (link, want) in [
    ("http://100.64.0.1:8787/", LinkPolicy.inside),
    ("http://100.64.0.1:8787/terminals/3?view=a#b", .inside),
    ("about:blank", .inside),
    ("http://100.64.0.1:8788/", .external),
    ("https://100.64.0.1:8787/", .external),
    ("http://100.64.0.2:8787/", .external),
    ("https://github.com/anchoo2kewl/llm-brain", .external),
    ("http://100.64.0.1:8787@evil.example/", .external),
    ("mailto:someone@example.com", .external),
    ("file:///etc/passwd", .block),
    ("javascript:alert(1)", .block),
    ("data:text/html,x", .block),
    ("intent://scan", .block),
] {
    expect(LinkPolicy.decide(URL(string: link)!, hub: hub) == want, "\(link) should be \(want)")
}

expect(LinkPolicy.decide(URL(string: "http://[::1]:8787/x")!, hub: "http://[0:0:0:0:0:0:0:1]:8787") == .inside, "IPv6 spelling")
expect(LinkPolicy.decide(URL(string: "http://[fd7a:115c:a1e0::2]:8787/")!, hub: "http://[fd7a:115c:a1e0::1]:8787") == .external, "another IPv6 host")
expect(LinkPolicy.decide(URL(string: "http://100.064.0.1:8787/")!, hub: "http://100.64.0.1:8787") == .external, "a leading zero is another host")
for (suggested, want) in [("a.txt", "a.txt"), ("../../etc/passwd", "passwd"), ("", "download"), (".", "download"), ("..", "download"), ("/", "download")] {
    expect(safeFileName(suggested) == want, "file name \(suggested) gave \(safeFileName(suggested))")
}

let one = "http://100.64.0.1:8787", two = "http://100.64.0.2:8787", three = "https://hub.tail1234.ts.net"
var saved = HubList.adding([one], to: "")
saved = HubList.adding([two], to: saved)
saved = HubList.adding([one, three], to: saved)
expect(HubList.decode(saved) == [[one, three], [two]], "newest first; a hub replaces one that shares an address")
expect(HubList.decode(HubList.removing(one, from: saved)) == [[two]], "remove")
expect(HubList.decode("\(one)\n\(two)") == [[one], [two]], "a list saved by the first version still loads")
expect(HubList.decode("http://example.com\nnot a url\n\(one) http://192.168.1.5\n") == [[one]], "a saved address must still pass the allow list")
expect((try? HubList.parse("\(one), \(three)\n\(one)/")) == [one, three], "several addresses, no copies")
expect((try? HubList.parse("\(one) http://192.168.1.5")) == nil, "one refused address refuses the entry")
expect((try? HubList.parse("  ")) == nil, "an empty entry")

let preset = HubList.preset("\(one) \(three)\n\(two)\n", to: "\(three)\nhttp://100.64.0.9:8787")
expect(preset.map { HubList.decode($0.hubs) } == [[one, three], [two], ["http://100.64.0.9:8787"]],
       "preset hubs go first and replace saved ones that share an address")
expect(preset?.first == one, "the first preset hub opens")
expect(HubList.preset("http://192.168.1.5\n", to: one)?.first == nil, "a preset must pass the allow list")
expect(HubList.preset("\(one)/ \(one)\r\n\(two)\r\n", to: "").map { HubList.decode($0.hubs) } == [[one], [two]],
       "a preset is read like typed addresses, also with CRLF line ends")

expect(HubRoute.node(in: Data(#"{"self":{"node":"studio"},"peers":[]}"#.utf8)) == "studio", "node name")
for bad in ["", "{}", "[1]", #"{"self":{"node":""}}"#, #"{"self":{"node":null}}"#, #"{"self":{"node":7}}"#, "<html>"] {
    expect(HubRoute.node(in: Data(bad.utf8)) == nil, "no node in \(bad)")
}
let slow = (address: one, node: "studio", seconds: 0.5)
let fast = (address: three, node: "studio", seconds: 0.1)
let impostor = (address: two, node: "laptop", seconds: 0.01)
expect(HubRoute.choose([slow, fast, impostor], first: one, expected: nil, current: nil)?.address == three, "fastest of the same hub")
expect(HubRoute.choose([slow, fast], first: one, expected: "studio", current: one)?.address == one, "keep an address that answers")
expect(HubRoute.choose([fast, impostor], first: one, expected: "studio", current: one)?.address == three, "move when it fails")
expect(HubRoute.choose([impostor], first: one, expected: "studio", current: one)?.address == nil, "never another hub")
expect(HubRoute.choose([impostor], first: one, expected: "studio", current: two)?.address == nil, "not even when it is in use")
expect(HubRoute.choose([slow, impostor], first: one, expected: nil, current: two)?.address == one,
       "with no node known, the first address decides, also against the one in use")

expect(HubRoute.moved(URL(string: one + "/terminals/3?q=a%20b#end"), from: one, to: three)?.absoluteString
       == three + "/terminals/3?q=a%20b#end", "same page on the new address")
let currentText = URL(string: one + "/terminals/3?view=text&embed=1")!
expect(HubRoute.textLink(currentText, on: currentText) == .stay, "stay on this session")
for (link, result): (String, HubRoute.TextLink) in [
    ("ABOUT:blank", .stay), (one + "/terminals/3?view=text&embed=1#details", .stay),
    (one + "/terminals/3?view=text", .block), (one + "/terminals/3?embed=1&view=text", .stay), (one + "/terminals/3?view=term", .page("/terminals/3?view=term")),
    (one + "/kits", .page("/kits")), (one + "/files/42", .browser), (one + "/hosts/a/download?path=x", .browser),
    (one + "//example.org/terminals/3", .block), (three + "/kits", .browser), ("javascript:alert(1)", .block),
] {
    expect(HubRoute.textLink(URL(string: link)!, on: currentText) == result, "Text link: \(link)")
}
expect(HubRoute.path(URL(string: one + "/settings?q=a%20b#end"), on: one) == "/settings?q=a%20b#end", "keep the Hub link")
expect(HubRoute.path(URL(string: three + "/settings"), on: one) == nil, "do not open an external page as a Hub link")
expect(PhonePage.terminalID(URL(string: "/terminals/5?view=text")) == 5, "a Hub link opens the native session")
expect(HubRoute.moved(nil, from: one, to: three)?.absoluteString == three + "/", "no page yet")
expect(HubRoute.moved(URL(string: "about:blank"), from: one, to: three)?.absoluteString == three + "/", "blank page")

expect(PhonePage.zoom(1.35, steps: 1) == 1.5, "larger text")
expect(PhonePage.zoom(1.35, steps: -1) == 1.2, "smaller text")
expect(PhonePage.zoom(2.4, steps: 1) == 2.4, "largest text")
expect(PhonePage.zoom(0.9, steps: -1) == 0.9, "smallest text")

expect(PhonePage.swipeGoesBack(dx: 80, dy: 10), "a swipe to the right goes back")
expect(!PhonePage.swipeGoesBack(dx: 40, dy: 0), "a short swipe stays")
expect(!PhonePage.swipeGoesBack(dx: 80, dy: 50), "a swipe that goes up or down stays")
expect(!PhonePage.swipeGoesBack(dx: -80, dy: 0), "a swipe to the left stays")
expect(PhonePage.keyboardCovers(height: 336, width: 440, windowWidth: 440), "a docked keyboard")
expect(!PhonePage.keyboardCovers(height: 0, width: 440, windowWidth: 440), "a keyboard that left")
expect(!PhonePage.keyboardCovers(height: 55, width: 820, windowWidth: 820), "the bar of a hardware keyboard")
expect(!PhonePage.keyboardCovers(height: 260, width: 320, windowWidth: 820), "a floating keyboard")

// The first screen: sessions of two hubs.
func session(_ id: Int64, host: String, state: AgentState, parent: Int64? = nil, owner: Bool = false,
             at: String = "2026-11-01T10:00:00Z") -> Terminal {
    var t = Terminal(id: id, title: "s", host: host, cli: "Claude Code", provider: "claude", cwd: "~",
                     status: "live", updated: at, state: state)
    t.hubNode = host
    t.needsOwner = owner
    if let parent {
        t.parentHub = host
        t.parentId = parent
    }
    return t
}
let rows: [(hub: String, terminal: Terminal)] = [
    (one, session(1, host: "studio", state: .working)),
    (two, session(1, host: "laptop", state: .idle, at: "2026-11-01T09:00:00Z")),
    (two, session(2, host: "laptop", state: .working, parent: 1)),
    (two, session(3, host: "laptop", state: .blocked, parent: 1, owner: true)),
    (two, session(4, host: "laptop", state: .idle, at: "2026-11-01T08:00:00Z")),
    (one, session(5, host: "studio", state: .waiting, owner: true)),
]
func ids(_ list: [Machine.Entry]) -> [String] {
    list.map { entry -> String in entry.terminal.host + "#" + String(entry.terminal.id) }
}
let board = SessionBoard(terminals: rows)
expect(Set(ids(board.needsYou)) == Set(["laptop#3", "studio#5"]), "needs you, at any depth")
expect(Set(ids(board.working)) == Set(["studio#1", "laptop#1"]), "a working child lifts its parent")
expect(ids(board.quiet) == ["laptop#4"], "quiet sessions")
expect(board.everything.count == 6, "each session once")
expect(Set(board.everything.map { $0.ref }).count == 6, "the same id on two hubs stays two sessions")
let studio = SessionBoard(terminals: rows, machine: "studio")
expect(ids(studio.everything).sorted() == ["studio#1", "studio#5"], "one machine")
var ended = session(9, host: "studio", state: .ended)
ended.status = "ended"
expect(SessionBoard(terminals: [(hub: one, terminal: ended)]).isEmpty, "ended sessions are not listed")

expect(plainAsk("Terminal notification (verify the screen before answering): The **adapter** is in `x`. ")
       == "The adapter is in x.", "an ask as plain text")

var locked = try JSONDecoder().decode(Terminal.self, from: Data(#"{"id":5,"title":"Build","host":"studio","cli":"Claude Code","provider":"claude","cwd":"~","status":"live","updated":"","category":"East","profile_label":"Personal"}"#.utf8))
expect(locked.lockPrefix == "🔒 East · ", "category differs from login")
locked.category = nil
expect(locked.lockPrefix.isEmpty, "unlocked session")
expect(NewSession(category: "East").form.contains { $0 == ("category", "East") }, "new category lock")
let form = NewSession(machine: "studio", cli: .codex, folder: " ~/projects ", prompt: "hi").form
let fields: [String] = form.map { pair -> String in pair.0 + "=" + pair.1 }
expect(fields == ["host=studio", "cli=codex", "path=~/projects", "prompt=hi", "format=json"], "new session form")

// The hub's Text page: only when the hub has the setting. The person's choice counts until the setting changes.
expect(PhonePage.phoneView(Data(#"{"ask":"off","phoneas":"term"}"#.utf8)) == "term", "the setting for phones")
expect(PhonePage.phoneView(Data(#"{"phoneas":"other"}"#.utf8)) == nil && PhonePage.phoneView(Data("<html>".utf8)) == nil, "an older hub")
for (page, want) in [("/terminals/12", true), ("/terminals/12/status", false), ("/terminals/new", false), ("/sessions/3", false), ("/", false)] {
    expect(PhonePage.isTerminal(URL(string: one + page + "?view=term")) == want, "terminal page " + page)
}

// The store keeps what it knows about an unchanged hub, and drops old states of a hub that no longer answers.
let store = SessionStore()
store.use([[one], [two]])
expect(store.hubs.map(\.id) == [one, two], "one entry for each saved hub")
store.use([[two]])
expect(store.hubs.map(\.id) == [two], "a removed hub goes")
var known = HubState(addresses: [two])
known.node = "laptop"
known.address = two
let kept = SessionStore.entries([[one], [two]], keeping: [known])
expect(kept[1] == known && kept[0] == HubState(addresses: [one]), "an unchanged hub keeps what is known")
expect(SessionStore.entries([[two, one]], keeping: [known]) == [HubState(addresses: [two, one])], "new addresses start again")
var dead = HubState(addresses: ["http://127.0.0.1:9"])
dead.address = "http://127.0.0.1:9"
dead.node = "studio"
dead.terminals = [session(1, host: "studio", state: .working)]
let after = await SessionStore.load(dead)
expect(after.address == nil && after.terminals.isEmpty && after.problem != nil, "a hub that does not answer")
expect(after.name == "studio", "it keeps its name")

expect(PhonePage.plainPunctuation("git log \u{2014}oneline \u{201C}a\u{201D} \u{2018}b\u{2019}") == "git log --oneline \"a\" 'b'",
       "a shell gets plain punctuation")

expect(!PhonePage.reconnects(afterAway: 5) && PhonePage.reconnects(afterAway: 31), "a new connection after a long absence")

// An address that does not answer must not delay one that does.
@Sendable func question(_ address: String) async -> HubProbe.Answer? {
    if address == "dead" {
        try? await Task.sleep(nanoseconds: 20_000_000_000)
        return nil
    }
    if address == "late" { try? await Task.sleep(nanoseconds: 400_000_000) }
    if address == "refused" { return nil }
    return (address, address == "stranger" ? "other" : "studio", 0.1)
}
func answers(_ addresses: [String], expected: String? = nil, current: String? = nil, wait: UInt64 = 100_000_000,
             limit: UInt64 = 2_000_000_000) async -> [String] {
    await HubProbe.collect(addresses, expected: expected, current: current, wait: wait, limit: limit,
                           question: question).map(\.address)
}
let began = Date()
let quick = await answers(["dead", "good"], expected: "studio")
expect(quick == ["good"] && Date().timeIntervalSince(began) < 1.5, "no wait for a dead address")
let both = await answers(["good", "late"], wait: 2_000_000_000, limit: 3_000_000_000)
expect(both == ["good", "late"], "an address just after the first one counts")
let wanted = await answers(["stranger", "late"], expected: "studio", wait: 10_000_000)
expect(wanted.contains("late"), "another machine's answer does not end the wait")
let inUse = await answers(["good", "late"], current: "late", wait: 10_000_000)
expect(inUse == ["good", "late"], "the address in use gets more time")
let limited = Date()
let gone = await answers(["good", "dead"], current: "dead", wait: 10_000_000, limit: 300_000_000)
expect(gone == ["good"] && Date().timeIntervalSince(limited) < 1.5, "but not without a limit")
let none = await answers(["refused", "refused"])
expect(none.isEmpty, "no answer")

// Each hub is asked on its own until the task ends. A question that ends with the task changes nothing.
let watched = SessionStore()
watched.use([["http://127.0.0.1:9"], ["http://127.0.0.1:10"]])
let watching = Task { await watched.watch(every: 50_000_000) }
for _ in 0..<200 where watched.hubs.contains(where: { $0.problem == nil }) {
    try? await Task.sleep(nanoseconds: 50_000_000)
}
watching.cancel()
await watching.value
expect(watched.hubs.allSatisfy { $0.problem != nil }, "each hub is asked")
await watched.refresh("http://127.0.0.1:11")
expect(watched.hubs.count == 2, "a hub that is not saved is not asked")
watched.use([["http://127.0.0.1:12"]])
let stopped = Task { await watched.refresh("http://127.0.0.1:12") }
stopped.cancel()
await stopped.value
expect(watched.hubs.first?.problem == nil, "a cancelled question does not mark a hub as down")

// Home network addresses: only https, only .local or private IPv4, and only with a complete pin and key.
let certificateData = Data("a certificate".utf8)
let certificate = SHA256.hash(data: certificateData).map { String(format: "%02x", $0) }.joined()
let secret = String(repeating: "5a", count: 32)
let fragment = "#bhpin=\(certificate)&bhkey=\(secret)"
let home = "https://my-mac.local:8788", homeIP = "https://192.168.1.2:8788"
expect(HubList.decode("\(home) \(homeIP)") == [], "a home address without a pin is refused")
let homeFile = "\(one) \(three) https://My-Mac.local:8788\(fragment) \(homeIP)/\(fragment.uppercased().replacingOccurrences(of: "BHPIN", with: "bhpin").replacingOccurrences(of: "BHKEY", with: "bhkey"))\n\(two)\n"
let plain = LanPins.shared.take(homeFile)
expect(plain == "\(one) \(three) \(home) \(homeIP)\n\(two)\n", "the text keeps plain addresses: \(plain)")
expect(!plain.contains(secret) && !plain.contains(certificate), "no key in the text that the app saves")
expect(HubList.decode(plain) == [[one, three, home, homeIP], [two]], "pinned addresses pass the allow list")
expect(LanPins.shared.pin(for: homeIP) == LanPin(certificate: certificate, key: secret), "hex in capitals reads the same")
for other in ["http://my-mac.local:8788", "https://my-mac.local:8789", "https://my-mac.local", "https://other.local:8788",
              "https://192.168.1.3:8788", "http://192.168.1.2:8788"] {
    expect((try? HubURL.validate(other)) == nil, "only the exact pinned address: \(other)")
}
for bad in ["http://10.0.0.5:8788\(fragment)", "https://example.com:8788\(fragment)", "https://8.8.8.8:8788\(fragment)",
            "https://172.32.0.1:8788\(fragment)", "https://192.169.0.1:8788\(fragment)", "https://010.0.0.1:8788\(fragment)",
            "https://.local:8788\(fragment)", "https://10.0.0.5\(fragment)", "https://u@10.0.0.5:8788\(fragment)",
            "https://10.0.0.5:8788/x\(fragment)", "https://10.0.0.5:8788?a=1\(fragment)",
            "https://10.0.0.5:8788#bhpin=\(certificate)", "https://10.0.0.5:8788#bhkey=\(secret)",
            "https://10.0.0.5:8788#bhpin=\(certificate)&bhkey=abc", "https://10.0.0.5:8788#section"] {
    let pins = LanPins()
    expect(pins.take(bad) == "" && pins.cookies().isEmpty, "refused pin: \(bad)")
}
for good in ["https://10.1.2.3:1\(fragment)", "https://172.16.0.1:8788\(fragment)", "https://172.31.255.1:8788\(fragment)"] {
    expect(LanPins().take(good) != "", "a private address: \(good)")
}

func cookieHeader(_ address: String) -> String? {
    var request = URLRequest(url: URL(string: address + "/api/terminals")!)
    LanPins.shared.authorize(&request)
    return request.value(forHTTPHeaderField: "Cookie")
}
expect(cookieHeader(home) == "bh_lan=\(secret)", "the key goes to its address")
expect(cookieHeader("wss" + home.dropFirst(5)) == "bh_lan=\(secret)", "and to the terminal socket at that address")
expect(cookieHeader("ws" + home.dropFirst(5)) == nil, "but not over a plain socket")
for other in [one, three, "https://my-mac.local:9999", "http://my-mac.local:8788", "https://evil.local:8788"] {
    expect(cookieHeader(other) == nil, "and to no other: \(other)")
}
let jar = LanPins.shared.cookies()
expect(Set(jar.map(\.domain)) == ["my-mac.local", "192.168.1.2"], "one cookie for each host")
expect(jar.allSatisfy { $0.isSecure && $0.isHTTPOnly && $0.sameSitePolicy == .sameSiteStrict && $0.path == "/" && $0.isSessionOnly },
       "a cookie that only https sends and no script reads")

expect(LanPins.matches(certificateData, LanPin(certificate: certificate, key: secret)), "the pinned certificate")
expect(!LanPins.matches(Data("another".utf8), LanPin(certificate: certificate, key: secret)), "another certificate")
final class NoSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}
func trustAnswer(_ host: String, _ port: Int, _ method: String = NSURLAuthenticationMethodServerTrust) -> URLSession.AuthChallengeDisposition {
    let space = URLProtectionSpace(host: host, port: port, protocol: "https", realm: nil, authenticationMethod: method)
    return LanPins.shared.answer(URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil,
        previousFailureCount: 0, failureResponse: nil, error: nil, sender: NoSender())).0
}
expect(trustAnswer("MY-MAC.local", 8788) == .cancelAuthenticationChallenge, "a pinned address without its certificate is refused")
expect(trustAnswer("my-mac.local", 9999) == .performDefaultHandling, "another port keeps the system's checks")
expect(trustAnswer("hub.tail1234.ts.net", 443) == .performDefaultHandling, "a tailnet name keeps the system's checks")
expect(trustAnswer("my-mac.local", 8788, NSURLAuthenticationMethodHTTPBasic) == .performDefaultHandling, "only certificates")

// Tailscale first: the home network only when no tailnet address of the hub answers.
let nearHome = (address: home, node: "studio", seconds: 0.005)
let farTailnet = (address: one, node: "studio", seconds: 0.6)
let otherMac = (address: two, node: "laptop", seconds: 0.001)
expect(HubRoute.choose([nearHome, farTailnet], first: one, expected: "studio", current: nil)?.address == one, "Tailscale wins, also when slower")
expect(HubRoute.choose([nearHome], first: one, expected: "studio", current: one)?.address == home, "home when Tailscale is silent")
expect(HubRoute.choose([nearHome, otherMac], first: one, expected: "studio", current: nil)?.address == home, "another Mac on Tailscale does not count")
expect(HubRoute.choose([nearHome, farTailnet], first: one, expected: "studio", current: home)?.address == one, "back to Tailscale when it answers")
expect(HubRoute.choose([nearHome], first: one, expected: "studio", current: home)?.address == home, "stay at home while Tailscale is silent")
let atHome = HubState(addresses: [one, home], address: home, node: "studio")
let onTailnet = HubState(addresses: [two], address: two, node: "laptop")
let left = SessionStore.withoutHomeAddresses([atHome, onTailnet], pins: .shared)
expect(left[0].address == nil && left[0].node == "studio" && left[1] == onTailnet, "a new network asks Tailscale again")

// A pull to refresh that ends early changes nothing either.
watched.use([["http://127.0.0.1:13"], ["http://127.0.0.1:14"]])
let pulled = Task { await watched.refresh() }
pulled.cancel()
await pulled.value
expect(watched.hubs.allSatisfy { $0.problem == nil }, "a cancelled refresh does not mark hubs as down")

// The back rule, the same as Android's EdgeSwipe.step: a session goes to the session list, the list to the hubs.
expect(PhonePage.back(sessionOpen: true) == .closeSession, "back from a session shows the session list")
expect(PhonePage.back(sessionOpen: false) == .showHubs, "back from the session list shows the hub list")

// The Reader reads the hub's chat view of a conversation (parts.html "item"). A synthetic page in its shape:
let readerPage = """
<div class="msg system k-text meta" id="m10">
<details class="metab"><summary>system context <span class="mut small">hello</span></summary><div class="txt">[status] ready</div></details>
</div><div class="msg user k-text" id="m11">
<div class="who">user <a class="mut small ts" href="#m11" title="2026-12-01T19:01:49.726Z">14:01:49</a> <a class="mut small" href="/messages/11/raw">raw</a></div>
<div class="txt">Fix the &#34;build&#34; &amp; run it &lt;now&gt; &#43;1 &#x1F600;</div>
</div><div class="msg assistant k-tool_use" id="m12">
<details class="tool"><summary><span class="tname">Bash</span> <span class="mut small">{ &#34;command&#34;: &#34;ls&#34; }</span></summary>
<div class="lbl">input</div><pre>{
  &#34;command&#34;: &#34;ls -la   src&#34;
}</pre>
<div class="lbl" id="m14">error</div><pre class="err">no such file
line 2</pre>
</details>
</div><div class="msg assistant k-tool_use" id="m15">
<details class="tool"><summary><span class="tname">Read</span> <span class="mut small">x</span> <span class="mut small">(no result yet)</span></summary>
<div class="lbl">input</div><pre>{&#34;file_path&#34;:&#34;/a/b.go&#34;}</pre>
</details>
</div><div class="msg user k-tool_result" id="m16">
<details class="tool"><summary><span class="tname">result</span> <span class="mut small">ok</span></summary><pre class="">package main</pre></details>
</div><div class="msg assistant k-thinking" id="m17">
<details class="think"><summary>thinking <span class="mut small">hm</span></summary><div class="txt">Let me look.</div></details>
</div><div class="msg assistant k-text" id="m18">
<div class="who">assistant <a class="mut small ts" href="#m18" title="t">x</a></div>
<div class="txt clamp">## Done
Fixed **two** files: `a.go` and
`b.go`.

```go
x := 1 &lt; 2
```
Tail</div><button type="button" class="more">show all</button>
</div>
"""
let read = ReaderFeed.parse(readerPage)
expect(read.map(\.id) == [10, 11, 12, 15, 16, 17, 18], "reader read: \(read.map(\.id))")
expect(read.map(\.kind) == [.context, .user, .tool, .tool, .result, .thinking, .assistant], "reader kinds: \(read.map(\.kind))")
expect(read[1].text == "Fix the \"build\" & run it <now> +1 😀", "entities: \(read[1].text)")
expect(read[2].tool == "Bash" && read[2].failed && read[2].output == "no such file\nline 2", "a folded failed result")
expect(ReaderFeed.toolLine(read[2]) == "Step details", "tool line: \(ReaderFeed.toolLine(read[2]))")
expect(read[3].output == nil && ReaderFeed.toolLine(read[3]) == "Reads a file", "a tool call that waits for its result")
expect(read[4].text == "package main" && !read[4].failed, "a result from a later page is its own row")
expect(read[0].text == "[status] ready" && read[5].text == "Let me look.", "context and thinking")
expect(read[6].blocks == [.heading("Done"), .text("Fixed **two** files: `a.go` and\n`b.go`."), .code("x := 1 < 2"), .text("Tail")],
       "markdown blocks: \(read[6].blocks)")
expect(ReaderFeed.blocks("```\nstill open") == [.code("still open")], "an open code block while the agent writes")
expect(ReaderFeed.parse("") == [] && ReaderFeed.parse("<div class=\"msg broken").isEmpty, "an empty or broken page")
expect(ReaderFeed.unescape("a &bogus; & &#xZZ; b") == "a &bogus; & &#xZZ; b", "unknown entities stay")
expect(ReaderFeed.path(session: 7, after: 0) == "/sessions/7/more?view=chat&after=0", "the first page")

let firstRows = Array(read.prefix(3))
expect(ReaderFeed.merged(firstRows, Array(read.dropFirst(2))).map(\.id) == read.map(\.id), "a repeated row is not added twice")
// Follow the bottom: the first page always opens at the bottom; later, only when the newest row was on the screen.
expect(ReaderFeed.follows(firstPage: true, bottomVisible: false), "opens at the bottom")
expect(ReaderFeed.follows(firstPage: false, bottomVisible: true), "follows new output at the bottom")
expect(!ReaderFeed.follows(firstPage: false, bottomVisible: false), "no jump after the person scrolled up")
expect(ReaderFeed.pollDelay(live: true) < ReaderFeed.pollDelay(live: false), "a stopped conversation is asked less often")

// The JSON route (hub 0.1.25): a result joins its call by id, also across pages; the HTML page is the fallback.
let jsonPage = Data(#"""
{"live":true,"last_id":24,"messages":[
 {"id":20,"role":"user","kind":"text","text":"go"},
 {"id":21,"role":"assistant","kind":"tool_use","tool_name":"Bash","tool_use_id":"t1","tool_input":"{\"command\":\"ls\"}"},
 {"id":22,"role":"assistant","kind":"tool_use","tool_name":"Read","tool_use_id":"t2","tool_input":"{}"},
 {"id":23,"role":"user","kind":"tool_result","tool_use_id":"t1","text":"a.go","is_error":true},
 {"id":24,"role":"system","kind":"text","meta":true,"text":"ctx"}]}
"""#.utf8)
let json = ReaderFeed.page(json: jsonPage)
expect(json?.live == true && json?.last == 24, "json page header")
expect(json?.rows.map(\.id) == [20, 21, 22, 24], "json rows: \(json?.rows.map(\.id) ?? [])")
expect(json?.rows[1].output == "a.go" && json?.rows[1].failed == true && json?.rows[3].kind == .context, "a joined result")
let later = ReaderFeed.page(json: Data(#"{"messages":[{"id":30,"role":"user","kind":"tool_result","tool_use_id":"t2","text":"pkg"}]}"#.utf8))
let joined = ReaderFeed.merged(json?.rows ?? [], later?.rows ?? [])
expect(joined.count == 4 && joined[2].output == "pkg", "a result on a later page joins its call")
expect(ReaderFeed.merged(Array(joined.prefix(2)), json?.rows.filter { $0.kind == .tool } ?? []).count == 3,
       "rows already there are not added; a newer call is")
let again = [ReaderItem(id: 23, kind: .result, text: "a.go", useID: "t1")]
expect(ReaderFeed.merged(Array(joined.prefix(2)), again).count == 2, "a folded result that comes again adds no row")
expect(ReaderFeed.page(json: Data("<div>".utf8)) == nil, "an HTML reply is no JSON page")
expect(ReaderFeed.page(json: Data(#"{"live":false,"last_id":5,"messages":null}"#.utf8))?.rows.isEmpty == true,
       "null messages: an empty page")
expect(ReaderFeed.lacksJSON(status: 404) && !ReaderFeed.lacksJSON(status: 500) && !ReaderFeed.lacksJSON(status: 200),
       "only a missing route falls back to HTML")
expect(ReaderFeed.jsonPath(session: 7, after: 3) == "/api/sessions/7/messages?after=3", "the JSON route")
expect(PhonePage.terminalID(URL(string: "http://h:1/terminals/42?view=term")) == 42
       && PhonePage.terminalID(URL(string: "http://h:1/workspace")) == nil, "the terminal of a page")

let terminalJSON = #"{"id":3,"title":"t","host":"h","cli":"Claude","provider":"claude","cwd":"~","status":"live","updated":"u","session_id":42}"#
expect((try? JSONDecoder().decode(Terminal.self, from: Data(terminalJSON.utf8)))?.sessionId == 42, "the terminal's transcript id")

// A tool's plain URL must retain the full sign-in request, not just the visible first line.
let signIn = "https://signin.example.test/oauth?request_uri=urn%3Aietf%3Aparams%3Aoauth%3Arequest_uri%3Ademo&state=a%2Bb%3D"
let detected = ReaderLinks.linked(AttributedString("Sign in: (\(signIn))"))
expect(detected.runs.compactMap(\.link).map(\.absoluteString) == [signIn], "plain sign-in URL keeps its complete query")
let markdownLink = try! AttributedString(markdown: "[https://label.example.test](https://target.example.test)")
expect(ReaderLinks.linked(markdownLink).runs.compactMap(\.link).first?.host == "target.example.test", "explicit Markdown target stays")
var unsafeLink = AttributedString("unsafe")
unsafeLink.link = URL(string: "file:///tmp/example")
expect(ReaderLinks.linked(unsafeLink).runs.allSatisfy { $0.link == nil }, "non-web links do not open")

expect(ReaderLinks.linked(AttributedString("README.md main.rs script.py test.sh")).runs.allSatisfy { $0.link == nil }, "file names are not web links")
expect(!PhonePage.showsDraft(terminal: false, all: false, reader: false, shell: false, direct: false), "failed terminal stops draft reader")
expect(!PhonePage.showsDraft(terminal: true, all: false, reader: false, shell: false, direct: true), "terminal shows only the prompt")
expect(PhonePage.showsDraft(terminal: true, all: false, reader: false, shell: false, direct: false), "draft replaces the prompt")
expect(!PhonePage.showsDraft(terminal: true, all: false, reader: true, shell: false, direct: false), "Text owns its field")
expect(!PhonePage.showsDraft(terminal: true, all: false, reader: false, shell: true, direct: false), "shell keeps the terminal")
expect(!PhonePage.showsDraft(terminal: true, all: true, reader: false, shell: false, direct: false), "web controls stay visible")
expect(PhonePage.directInput(enabled: true, reader: false, shell: false, answering: false), "only the terminal prompt")
expect(!PhonePage.directInput(enabled: false, reader: false, shell: false, answering: false), "optional message box")
expect(!PhonePage.directInput(enabled: true, reader: true, shell: false, answering: false), "Reader keeps its message box")
expect(!PhonePage.directInput(enabled: true, reader: false, shell: true, answering: false), "shell keeps command field")
expect(!PhonePage.directInput(enabled: true, reader: false, shell: false, answering: true), "typed answer needs a field")

if failures > 0 { exit(1) }
print("app-ios tests: ok")
