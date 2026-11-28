// Runs the app's page script in WebKit on a small copy of the hub's terminal page. Run app-ios/test.sh.
import AppKit
import WebKit

let fixture = """
<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
<style>.term{height:50px}.keys button{height:40px}.tabbar{height:64px}</style></head><body>
<header class="bar">site</header><main class="wrapw"><div class="termtop"><p class="eyebrow">x</p><h1>title</h1></div>
<div class="termbar"><button>Chat</button></div><div id="term" class="term"></div>
<div class="keys" id="termkeys"><div class="keyrow"><button>Esc</button></div><div class="quick"><button>yes</button></div>
<form class="line"><input id="termin"><button>Send</button></form></div><textarea id="xterm"></textarea>
<p class="mut small">help</p></main><nav class="tabbar">menu</nav></body></html>
"""

let state = """
JSON.stringify(['header.bar', '.tabbar', '.termtop', '.termbar', '.quick', '.line', '.keyrow'].filter(function (s) {
  return getComputedStyle(document.querySelector(s)).display !== 'none';
}))
"""

/// Each step runs JavaScript, then names the parts that must still show.
let steps: [(name: String, script: String, shown: [String])] = [
    ("keyboard down", "0", [".tabbar", ".termtop", ".termbar", ".quick", ".line", ".keyrow"]),
    ("keyboard up from the terminal", "document.getElementById('xterm').focus(); bhPhone.keyboard(true)", [".keyrow"]),
    ("keyboard closed", "bhPhone.keyboard(false)", [".tabbar", ".termtop", ".termbar", ".quick", ".line", ".keyrow"]),
    // On a phone the tap on the line comes first, then the keyboard.
    ("the line in use", "document.getElementById('termin').focus(); bhPhone.keyboard(true)", [".line", ".keyrow"]),
    ("a tap that takes the focus keeps the line", "document.getElementById('termin').blur()", [".line", ".keyrow"]),
    ("back to the terminal", "document.getElementById('xterm').blur(); document.getElementById('xterm').focus()", [".keyrow"]),
    ("keyboard down again", "bhPhone.keyboard(false)", [".tabbar", ".termtop", ".termbar", ".quick", ".line", ".keyrow"]),
]

final class Run: NSObject, WKNavigationDelegate {
    var failures = 0
    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) { step(0, web) }

    func step(_ index: Int, _ web: WKWebView) {
        guard index < steps.count else { return size(web) }
        let one = steps[index]
        web.evaluateJavaScript(one.script + ";" + state) { value, error in
            let shown = (value as? String).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) }
            if shown != one.shown { self.failures += 1; print("FAIL: \(one.name): \(String(describing: shown ?? nil)) \(error?.localizedDescription ?? "")") }
            self.step(index + 1, web)
        }
    }

    /// The terminal takes the height that the keys and the menu leave.
    func size(_ web: WKWebView) {
        let measure = """
        (function () { var t = document.getElementById('term').getBoundingClientRect();
        var used = t.bottom + window.scrollY + document.getElementById('termkeys').offsetHeight + document.querySelector('.tabbar').offsetHeight;
        return JSON.stringify({ok: Math.abs(window.innerHeight - used) <= 6 && t.height >= 64, inner: window.innerHeight,
        viewport: window.visualViewport && window.visualViewport.height, top: t.top, height: t.height,
        keys: document.getElementById('termkeys').offsetHeight, menu: document.querySelector('.tabbar').offsetHeight,
        set: document.documentElement.style.getPropertyValue('--bh-term-h'), scroll: window.scrollY}); })()
        """
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            web.evaluateJavaScript(measure) { value, _ in
                let report = value as? String ?? "no reply"
                if !report.contains("\"ok\":true") { self.failures += 1; print("FAIL: the terminal height: \(report)") }
                if self.failures > 0 { exit(1) }
                print("app-ios page tests: ok")
                exit(0)
            }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let configuration = WKWebViewConfiguration()
configuration.websiteDataStore = .nonPersistent()
configuration.userContentController.addUserScript(
    WKUserScript(source: PhonePage.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
let frame = NSRect(x: 0, y: 0, width: 440, height: 800)
let web = WKWebView(frame: frame, configuration: configuration)
let window = NSWindow(contentRect: frame.offsetBy(dx: -3000, dy: -3000), styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = web
let run = Run()
web.navigationDelegate = run
web.loadHTMLString(fixture, baseURL: URL(string: "http://127.0.0.1/terminals/3"))
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL: WebKit did not finish"); exit(1) }
app.run()
