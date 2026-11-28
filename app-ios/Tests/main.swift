// Checks the link rules and the saved hub list. Run app-ios/test.sh (it needs only the Swift compiler).
import Foundation

var failures = 0
func expect(_ ok: Bool, _ what: String) {
    if !ok { failures += 1; print("FAIL: \(what)") }
}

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

var saved = HubList.adding("http://100.64.0.1:8787", to: "")
saved = HubList.adding("http://100.64.0.2:8787", to: saved)
saved = HubList.adding("http://100.64.0.1:8787", to: saved)
expect(HubList.decode(saved) == ["http://100.64.0.1:8787", "http://100.64.0.2:8787"], "newest first, no copies")
expect(HubList.decode(HubList.removing("http://100.64.0.1:8787", from: saved)) == ["http://100.64.0.2:8787"], "remove")
expect(HubList.decode("http://example.com\nnot a url\n") == [], "a saved address must still pass the allow list")

if failures > 0 { exit(1) }
print("app-ios tests: ok")
