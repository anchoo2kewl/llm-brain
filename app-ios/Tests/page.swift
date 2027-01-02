// Runs the app's page script in WebKit on a small copy of the hub's terminal page. Run app-ios/test.sh.
import AppKit
import WebKit

let fixture = """
<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
<style>.term{height:50px}.keys button{height:40px}.tabbar{height:64px}</style></head><body>
<header class="bar">site</header><main class="wrapw"><div class="termtop"><p class="eyebrow">x</p><h1>title</h1></div>
<div class="termbar"><button>Chat</button></div><div id="term" class="term"><div class="xterm enable-mouse-events"><div class="xterm-screen"><div class="xterm-rows"><div style="height:20px">row</div></div></div></div></div>
<div class="keys" id="termkeys"><div class="keyrow" style="display:flex"><button data-key="esc">Esc</button><button data-key="tab">Tab</button><button data-key="enter">Enter</button><button data-key="ctrlc">Interrupt</button></div><div class="quick"><button>yes</button></div>
<form class="line"><input id="termin"><button>Send</button></form></div><textarea class="xterm-helper-textarea"></textarea>
<p class="mut small">help</p></main><nav class="tabbar">menu</nav></body></html>
"""

let state = """
JSON.stringify(['header.bar', '.tabbar', '.termtop', '.termbar', '.keys'].filter(function (s) {
  return getComputedStyle(document.querySelector(s)).display !== 'none';
}))
"""

/// Stands in for WebKit's socket, so the test sees what the app's script sends. It goes in before that script.
let fakeSocket = """
window.sent = [];
window.WebSocket = function (url) {
  var socket = new EventTarget();
  socket.url = url; socket.readyState = 1; socket.closed = false;
  socket.send = function (bytes) { window.sent.push(new TextDecoder().decode(bytes)); };
  socket.close = function () { socket.closed = true; socket.readyState = 2; };
  return socket;
};
"""

/// The socket, the typed text and the terminal's colours. Each line must give true.
let link = #"""
var wrong = [];
function check(name, ok) { if (!ok) wrong.push(name); }
function took() { var out = window.sent; window.sent = []; return JSON.stringify(out); }
function later(ms) { return new Promise(function (done) { setTimeout(done, ms); }); }
check('the theme is dark', localStorage.getItem('llmb.theme') === 'dark');
window.Terminal = function (options) { this.options = options; };
var made = new window.Terminal({ fontSize: 12, theme: { background: '#ffffff' } }).options;
check('a least contrast', made.minimumContrastRatio === 4.5 && made.theme.background === '#0d1117' && made.fontSize === 12);
check('no socket yet', await bhLink.send('x') === false && bhLink.key('esc') === false);
var other = new window.WebSocket('ws://127.0.0.1/fs/ws');
other.dispatchEvent(new Event('message'));
check('another socket is not the terminal', await bhLink.send('x') === false);
var socket = new window.WebSocket('ws://127.0.0.1/terminals/3/ws?cols=40&rows=20');
check('not before the terminal answers', await bhLink.send('x') === false && took() === '[]');
socket.dispatchEvent(new Event('message'));
var first = bhLink.send('ls -l');
check('Enter comes later', took() === JSON.stringify(['ls -l']));
check('one send at a time', await bhLink.send('echo two') === false && took() === '[]');
check('a send is true after its Enter', await first === true && took() === JSON.stringify(['\r']));
for (const name of ['ctrlc', 'esc']) {
  var cut = bhLink.send('rm x');
  bhLink.key(name);
  await later(300);
  check(name + ' cancels the Enter', await cut === false && took() === JSON.stringify(['rm x', name === 'esc' ? '\u001b' : '\u0003']));
}
bhLink.send('a\u001b[201~b\u0007\u0003c\u009bd');
await later(300);
check('control characters go', took() === JSON.stringify(['a[201~bcd', '\r']));
bhLink.send('one\r\ntwo');
await later(300);
check('many lines are one paste', took() === JSON.stringify(['\u001b[200~one\rtwo\u001b[201~', '\r']));
bhLink.send('');
check('no text is Enter', took() === JSON.stringify(['\r']));
check('a key', bhLink.key('esc') === true && took() === JSON.stringify(['\u001b']));
check('only known keys', bhLink.key('toString') === false && bhLink.key('nope') === false && took() === '[]');
var ended = null;
socket.onclose = function (event) { ended = event.code; };
bhLink.reconnect();
check('a dropped socket tells the page', ended === 1006 && socket.closed && await bhLink.send('x') === false);
var again = new window.WebSocket('ws://127.0.0.1/terminals/3/ws');
again.dispatchEvent(new Event('message'));
took();
var broken = bhLink.send('half');
bhLink.reconnect();
await later(300);
check('a lost connection cancels the Enter', await broken === false && took() === JSON.stringify(['half']));
var silent = new window.WebSocket('ws://127.0.0.1/terminals/3/ws');
var lost = false;
silent.onclose = function () { lost = true; };
silent.dispatchEvent(new Event('message'));
bhLink.send('hello');
await later(6600);
check('a socket with no reply is replaced', lost && silent.closed);
var alive = new window.WebSocket('ws://127.0.0.1/terminals/3/ws');
alive.dispatchEvent(new Event('message'));
bhLink.send('hello');
await later(300);
alive.dispatchEvent(new Event('message'));
await later(6300);
check('a socket that replies stays', !alive.closed);
took();
var xterm = document.querySelector('.xterm'), wheels = [];
xterm.addEventListener('wheel', function (e) { wheels.push(e.deltaY); });
bhScroll(250);
check('a swipe down scrolls back: one wheel event for each 5 lines', JSON.stringify(wheels) === '[-1,-1]');
bhScroll(-150);
check('a swipe up scrolls on', JSON.stringify(wheels) === '[-1,-1,1]');
xterm.classList.remove('enable-mouse-events');
wheels = [];
bhScroll(45);
check('without tmux mouse reports, one wheel event for each line', JSON.stringify(wheels) === '[-1,-1]');
xterm.classList.add('enable-mouse-events');
check('the scroll meter is off at first', bhMeter.samples() === '');
var render = null;
window.bhTerm = { onRender: function (f) { render = f; } };
bhMeter.on(true);
bhScroll(250);
render();
render();
var samples = JSON.parse(bhMeter.samples());
check('the meter times a wheel event to the next render, once', samples.latencies.length === 1 && samples.latencies[0] >= 0);
check('the meter has frame times', Array.isArray(samples.frames));
bhMeter.on(false);
check('the meter goes off', bhMeter.samples() === '');
return wrong.join(', ');
"""#

/// Each step runs JavaScript, then names the parts that must still show.
let all = ["header.bar", ".tabbar", ".termtop", ".termbar", ".keys"]
let steps: [(name: String, script: String, shown: [String])] = [
    ("only the terminal", "0", []),
    ("only the terminal with the keyboard up", "bhPhone.keyboard(true)", []),
    ("keyboard closed", "bhPhone.keyboard(false)", []),
    ("all of the hub's buttons", "bhPhone.all(true)", all),
    ("all buttons with the keyboard up", "bhPhone.keyboard(true)", [".keys"]),
    ("terminal only again", "bhPhone.keyboard(false); bhPhone.all(false)", []),
]

/// Whether a touch on the terminal can open the keyboard.
let typing = """
(function () { var area = document.querySelector('.xterm-helper-textarea');
function state() { return area.readOnly + ' ' + area.getAttribute('inputmode'); }
var out = [state()]; bhPhone.direct(true); out.push(state()); bhPhone.direct(false); out.push(state());
bhPhone.all(true); out.push(state()); bhPhone.all(false); out.push(state()); return out.join(', '); })()
"""

@MainActor
private final class Loaded: NSObject, WKNavigationDelegate {
    var done: () -> Void = {}
    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) { done() }
}

/// The app's fonts on a page with a policy like the hub's, where the page's own font download is blocked.
@MainActor
func fontProblems() async -> [String] {
    func base64(_ name: String) -> String {
        let file = "hub/internal/web/static/fonts/JetBrainsMonoNerdFont-\(name).ttf"
        return (try? Data(contentsOf: URL(fileURLWithPath: file)))?.base64EncodedString() ?? ""
    }
    let regular = base64("Regular"), bold = base64("Bold")
    if regular.isEmpty || bold.isEmpty { return ["the font files are not where build.sh takes them"] }
    guard let rule = try? await WKContentRuleListStore.default()
        .compileContentRuleList(forIdentifier: "bh-fonts-test", encodedContentRuleList: PhonePage.fontRule)
    else { return ["WebKit does not accept the content rule"] }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.add(rule)
    configuration.userContentController.addUserScript(WKUserScript(
        source: PhonePage.fontScript(regular: regular, bold: bold), injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), configuration: configuration)
    let page = """
    <meta http-equiv="Content-Security-Policy" content="default-src 'self'; style-src 'unsafe-inline'">
    <style>@font-face{font-family:"JetBrainsMono Nerd Font";src:url(/static/fonts/JetBrainsMonoNerdFont-Regular.ttf)}</style><p>x</p>
    """
    let loaded = Loaded()
    web.navigationDelegate = loaded
    await withCheckedContinuation { done in
        loaded.done = { done.resume() }
        web.loadHTMLString(page, baseURL: URL(string: "http://127.0.0.1:9/terminals/3"))
    }
    // A monospace font gives narrow and wide letters one width. The fallback, Times, does not.
    let measure = """
    await new Promise(function (r) { setTimeout(r, 200); });
    var pen = document.createElement('canvas').getContext('2d');
    return ['', 'bold '].map(function (weight) {
      pen.font = weight + '40px "JetBrainsMono Nerd Font", Times';
      return pen.measureText('iiiiiiii').width === pen.measureText('WWWWWWWW').width;
    }).concat([Array.from(document.fonts).filter(function (f) { return f.status === 'loaded'; }).length >= 2]).join();
    """
    do {
        let result = try await web.callAsyncJavaScript(measure, arguments: [:], in: nil, contentWorld: .page) as? String
        return result == "true,true,true" ? [] : ["regular, bold, loaded: \(result ?? "no reply")"]
    } catch {
        return [error.localizedDescription]
    }
}

final class Run: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private var reports: [String] = []

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let state = message.body as? String, state.hasPrefix("terminal:") { reports.append(state) }
    }

    var failures = 0
    private var otherPage = false
    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        if reports != ["terminal:http://127.0.0.1/terminals/3"] {
            failures += 1
            print("FAIL: native input must appear only on the terminal page")
        }
        if otherPage { return checkOtherPage(web) }
        web.evaluateJavaScript(typing) { value, error in
            let want = "true none, false text, true none, false text, true none"
            if value as? String != want {
                self.failures += 1
                print("FAIL: typing in the terminal: \(value ?? error?.localizedDescription ?? "")")
            }
            web.callAsyncJavaScript(link, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case .success(let value) where value as? String == "": break
                default:
                    self.failures += 1
                    print("FAIL: the terminal connection: \(result)")
                }
                self.step(0, web)
            }
        }
    }

    /// A page without a terminal keeps its own look; only the keyboard takes its bottom menu.
    func checkOtherPage(_ web: WKWebView) {
        let script = """
        (function () { function shown(s) { return getComputedStyle(document.querySelector(s)).display !== 'none'; }
        window.scrollTo(0, 300); var place = window.scrollY; bhPhone.direct(false); bhPhone.all(false);
        if (window.scrollY !== place || place === 0) return 'the list lost its place: ' + place + ' ' + window.scrollY;
        var before = [shown('header.bar'), shown('.tabbar')]; bhPhone.keyboard(true);
        var up = [shown('header.bar'), shown('.tabbar')]; bhPhone.keyboard(false);
        return JSON.stringify(before.concat(up, [shown('.tabbar')])); })()
        """
        web.evaluateJavaScript(script) { value, error in
            if value as? String != "[true,true,true,false,true]" {
                self.failures += 1
                print("FAIL: a page without a terminal: \(value ?? error?.localizedDescription ?? "")")
            }
            Task { @MainActor in
                for problem in await fontProblems() { self.failures += 1; print("FAIL: fonts: \(problem)") }
                if self.failures > 0 { exit(1) }
                print("app-ios page tests: ok")
                exit(0)
            }
        }
    }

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
        var used = t.bottom + window.scrollY;
        return JSON.stringify({ok: Math.abs(window.innerHeight - used) <= 6 && t.height >= window.innerHeight * 0.95,
        inner: window.innerHeight, height: t.height, used: used}); })()
        """
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            web.evaluateJavaScript(measure) { value, _ in
                let report = value as? String ?? "no reply"
                if !report.contains("\"ok\":true") { self.failures += 1; print("FAIL: the terminal height: \(report)") }
                self.otherPage = true
                web.loadHTMLString("<header class=\"bar\">site</header><main><div style=\"height:3000px\">list</div><form id=ttform><textarea></textarea></form></main><nav class=\"tabbar\">menu</nav>",
                                   baseURL: URL(string: "http://127.0.0.1/terminals/3?view=text"))
            }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let configuration = WKWebViewConfiguration()
configuration.websiteDataStore = .nonPersistent()
for early in [fakeSocket, PhonePage.earlyScript] {
    configuration.userContentController.addUserScript(
        WKUserScript(source: early, injectionTime: .atDocumentStart, forMainFrameOnly: true))
}
configuration.userContentController.addUserScript(
    WKUserScript(source: PhonePage.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
let frame = NSRect(x: 0, y: 0, width: 440, height: 800)
let web = WKWebView(frame: frame, configuration: configuration)
let window = NSWindow(contentRect: frame.offsetBy(dx: -3000, dy: -3000), styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = web
let run = Run()
web.configuration.userContentController.add(run, name: "bh")
web.navigationDelegate = run
web.loadHTMLString(fixture, baseURL: URL(string: "http://127.0.0.1/terminals/3"))
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL: WebKit did not finish"); exit(1) }
app.run()
