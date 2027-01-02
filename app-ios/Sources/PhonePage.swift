import Foundation

/// What the iPhone app changes on the hub's own pages. It needs no change on the hub.
enum PhonePage {
    /// A new connection takes about two seconds. After a short time away, the old one still works, and a send that
    /// gets no reply replaces it.
    static func reconnects(afterAway seconds: Double) -> Bool { seconds >= 30 }

    static func directInput(enabled: Bool, reader: Bool, shell: Bool, answering: Bool) -> Bool {
        enabled && !reader && !shell && !answering
    }

    static func showsDraft(terminal: Bool, all: Bool, reader: Bool, shell: Bool, direct: Bool) -> Bool {
        terminal && !all && !reader && !shell && !direct
    }

    /// iOS changes straight quotes and double hyphens as you type. A shell needs them as they are.
    static func plainPunctuation(_ text: String) -> String {
        [("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{2018}", "'"), ("\u{2019}", "'"), ("\u{2014}", "--"), ("\u{2013}", "-")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// The text size is the web view's page zoom. The hub's terminal uses 12 points at zoom 1.
    /// The hub sends its two terminal fonts, 5 MB together, again for each page. The app holds the same files, so a
    /// content rule stops that download, and `fontScript` gives the page the app's copies.
    static let fontRule = #"""
    [{"trigger":{"url-filter":"/static/fonts/JetBrainsMonoNerdFont-.*\\.ttf"},"action":{"type":"block"}}]
    """#

    /// The two fonts as base64, under the family name that the hub's style sheet uses. A font made from bytes is no
    /// download, so the page's content security policy lets it in.
    static func fontScript(regular: String, bold: String) -> String {
        """
        (function () {
          if (!window.FontFace || !document.fonts) return;
          [["400", "\(regular)"], ["600 700", "\(bold)"]].forEach(function (font) {
            var text = atob(font[1]), bytes = new Uint8Array(text.length);
            for (var i = 0; i < text.length; i++) bytes[i] = text.charCodeAt(i);
            document.fonts.add(new FontFace("JetBrainsMono Nerd Font", bytes, { weight: font[0], style: "normal" }));
          });
        })();
        """
    }

    static let defaultZoom = 1.35
    static let zoomRange = 0.9...2.4

    /// A hub page that shows one terminal.
    static func isTerminal(_ url: URL?) -> Bool {
        guard let path = url?.path else { return false }
        return path.range(of: "^/terminals/[0-9]+$", options: .regularExpression) != nil
    }

    /// The hub's Text page of a terminal, without the hub's own menus. A hub from before 0.1.50 has no such page: the
    /// app's Reader shows there. The Android app has the same rules (SessionBoard.kt).
    static func textPage(_ id: Int64) -> String { "/terminals/\(id)?view=text&embed=1" }

    /// The setting "On a phone, open as" in the reply of /api/prefs: "text" or "term". Nil: a hub without Text pages.
    static func phoneView(_ prefs: Data) -> String? {
        let all = (try? JSONSerialization.jsonObject(with: prefs)) as? [String: Any]
        return (all?["phoneas"] as? String).flatMap { ["text", "term"].contains($0) ? $0 : nil }
    }

    /// The terminal of a terminal page, else nil.
    static func terminalID(_ url: URL?) -> Int64? {
        guard isTerminal(url), let last = url?.lastPathComponent else { return nil }
        return Int64(last)
    }

    /// True for a full keyboard over the window. `height` and `width` are the part of the window it covers. A
    /// hardware keyboard shows only a thin bar, and an iPad's floating keyboard is narrow: the menus stay for both.
    static func keyboardCovers(height: Double, width: Double, windowWidth: Double) -> Bool {
        height > 120 && width >= windowWidth * 0.9
    }

    /// A swipe from the left edge goes back when it moves this far, and more to the right than up or down.
    /// The Android app uses the same numbers (EdgeSwipe.java). The edge itself is UIKit's screen edge.
    static let backDistance = 60.0

    /// Where a swipe from the left edge goes: a session (Reader, terminal or hub pages) to the session list, the
    /// session list to the hub list. The same rule as the Android app (EdgeSwipe.step). Page history plays no part.
    enum BackStep: Equatable { case closeSession, showHubs }
    static func back(sessionOpen: Bool) -> BackStep { sessionOpen ? .closeSession : .showHubs }
    static func swipeGoesBack(dx: Double, dy: Double) -> Bool {
        dx >= backDistance && dx > 2 * abs(dy)
    }

    static func zoom(_ value: Double, steps: Int) -> Double {
        let next = ((value + 0.15 * Double(steps)) * 100).rounded() / 100
        return min(max(next, zoomRange.lowerBound), zoomRange.upperBound)
    }

    /// Runs before the hub's own scripts, on each page:
    /// - The dark theme. Agent CLIs print light text, which the hub's light terminal cannot show.
    /// - A least contrast for terminal text, whatever colours a program uses.
    /// - A hold on the terminal's own websocket. The app's input box sends through it, so typing is as fast as the
    ///   connection. A send says false when the socket cannot take it, and a socket that gives no reply is replaced.
    static let earlyScript = #"""
(function () {
  "use strict";
  try { localStorage.setItem("llmb.theme", "dark"); } catch (e) { /* no storage */ }

  var Real;
  function PhoneTerminal(options) {
    // Kept for the scroll meter (touchScroll), which needs the terminal's render events.
    return window.bhTerm = new Real(Object.assign({}, options, { minimumContrastRatio: 4.5, scrollback: 3000, cursorBlink: false,
      theme: { background: "#0d1117", foreground: "#e6edf3", cursor: "#e6edf3", selectionBackground: "#33467c" } }));
  }
  Object.defineProperty(window, "Terminal", { configurable: true,
    get: function () { return Real && PhoneTerminal; }, set: function (value) { Real = value; } });

  var current = null, live = false, heard = 0, encoder = new TextEncoder();
  function tell(state) {
    try { window.webkit.messageHandlers.bh.postMessage(state); } catch (e) { /* not in the app */ }
  }
  var Socket = window.WebSocket;
  function HeldSocket(url, protocols) {
    var socket = protocols === undefined ? new Socket(url) : new Socket(url, protocols);
    if (/\/terminals\/\d+\/ws(\?|$)/.test(String(url))) {
      current = socket;
      live = false;
      socket.addEventListener("message", function () {
        if (current !== socket) return;
        heard++;
        if (!live) { live = true; tell("up"); }
      });
      socket.addEventListener("close", function () {
        if (current !== socket) return;
        current = null;
        live = false;
        tell("down");
      });
    }
    return socket;
  }
  HeldSocket.prototype = Socket.prototype;
  ["CONNECTING", "OPEN", "CLOSING", "CLOSED"].forEach(function (name) { HeldSocket[name] = Socket[name]; });
  window.WebSocket = HeldSocket;

  function ready() { return !!current && live && current.readyState === 1; }
  /// A dead connection can still look open. This drops it, and tells the page, which connects again.
  function reconnect() {
    var socket = current;
    if (!socket) return;
    dropEnter();
    var closed = socket.onclose;
    current = null;
    live = false;
    socket.onopen = socket.onmessage = socket.onclose = null;
    try { socket.close(); } catch (e) { /* closing */ }
    tell("down");
    if (closed) closed.call(socket, { code: 1006, reason: "" });
  }
  function expectReply(socket) {
    var before = heard;
    setTimeout(function () { if (current === socket && heard === before) reconnect(); }, 6000);
  }
  // The Enter that follows a text. One send at a time: two texts must not join.
  var pending = null;
  function dropEnter() {
    if (!pending) return;
    clearTimeout(pending.timer);
    var done = pending.done;
    pending = null;
    done(false);
  }
  var keys = { esc: "\x1b", tab: "\t", stab: "\x1b[Z", up: "\x1b[A", down: "\x1b[B", left: "\x1b[D", right: "\x1b[C",
    ctrlc: "\x03", ctrld: "\x04", enter: "\r" };

  window.bhLink = {
    /// The text, then Enter. Control characters go, so a pasted text cannot end the paste and run a command.
    /// The result is true only after Enter went.
    send: function (text) {
      if (!ready() || pending) return Promise.resolve(false);
      var socket = current;
      var clean = String(text).replace(/\r\n?/g, "\n").replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, "");
      if (!clean) {
        socket.send(encoder.encode("\r"));
        expectReply(socket);
        return Promise.resolve(true);
      }
      // As the hub does: a long or multi-line text goes in as one paste, so a new line does not send early.
      var paste = clean.length > 200 || clean.indexOf("\n") >= 0;
      socket.send(encoder.encode(paste ? "\x1b[200~" + clean.replace(/\n/g, "\r") + "\x1b[201~" : clean));
      expectReply(socket);
      // Enter comes later, or a CLI can take it as a part of the text.
      return new Promise(function (done) {
        pending = { done: done, timer: setTimeout(function () {
          pending = null;
          var open = current === socket && socket.readyState === 1;
          if (open) socket.send(encoder.encode("\r"));
          done(open);
        }, 150) };
      });
    },
    key: function (name) {
      if (!ready() || !Object.prototype.hasOwnProperty.call(keys, name)) return false;
      // An interrupt or Escape cancels a send: its Enter must not follow.
      if (name === "ctrlc" || name === "esc") dropEnter();
      current.send(encoder.encode(keys[name]));
      if (name === "enter") expectReply(current);
      return true;
    },
    reconnect: reconnect
  };
})();
"""#

    /// The app adds this script to each page. A terminal page shows only the terminal: the app has the keys and the
    /// input box. The app can show all of the hub's buttons instead. With the keyboard up, the hub's menus go. The
    /// hub's content rules refuse a style element, so the rules go in through a style sheet object.
    static let script = main + touchScroll
    private static let main = #"""
(function () {
  "use strict";
  var root = document.documentElement;
  var term = document.getElementById("term");
  var terminal = !!term && /^\/terminals\/\d+$/.test(location.pathname);
  var sheet = new CSSStyleSheet();
  var compact = "html.bh-term:not(.bh-all)";
  sheet.replaceSync([
    // With the keyboard up, the hub's bottom menu goes, on every page.
    "html.bh-kb { --tabbar-h: 0px !important; }",
    "html.bh-kb .tabbar { display: none !important; }",
    // A terminal page: only the terminal. The app has a thin bar above it, and the keys and input box below it.
    compact + " { --tabbar-h: 0px !important; --bar-h: 0px !important; }",
    ["header.bar", "a.skip", ".tabbar", ".termtop", ".termbar", "main > p.mut.small", ".keys"]
      .map(function (part) { return compact + " " + part; }).join(", ") + " { display: none !important; }",
    compact + " main.wrapw { margin: 0 !important; padding: 0 !important; max-width: none !important; }",
    compact + " .term { height: var(--bh-term-h, 70vh) !important; min-height: 0 !important; margin: 0 !important;" +
      " border: 0 !important; border-radius: 0 !important; padding: 2px !important; }",
    "html.bh-term .keyrow button { min-height: 44px !important; min-width: 44px !important; }",
    // Keyboard up with all of the hub's buttons.
    "html.bh-term.bh-kb .termtop, html.bh-term.bh-kb .termbar, html.bh-term.bh-kb header.bar { display: none !important; }"
  ].join("\n"));
  document.adoptedStyleSheets = Array.prototype.concat.call(Array.from(document.adoptedStyleSheets), sheet);
  if (terminal) {
    root.classList.add("bh-term");
    window.webkit?.messageHandlers?.bh?.postMessage("terminal:" + location.href);
  }
  var keys = document.getElementById("termkeys");

  // The terminal gets all the height that is left. It resizes itself when its box changes.
  function fit() {
    if (!terminal || root.classList.contains("bh-all")) return;
    var height = window.visualViewport ? window.visualViewport.height : window.innerHeight;
    var above = term.getBoundingClientRect().top + window.scrollY;
    var note = document.getElementById("termmsg");
    var below = (keys ? keys.offsetHeight : 0) + (note ? note.offsetHeight : 0);
    // Never taller than the room that is left.
    var next = Math.max(64, Math.floor(height - above - below - 4)) + "px";
    if (root.style.getPropertyValue("--bh-term-h") !== next) root.style.setProperty("--bh-term-h", next);
  }

  // A touch on the terminal must not open the keyboard, unless the person asks to type there.
  var direct = false;
  function typing() {
    var area = document.querySelector(".xterm-helper-textarea");
    if (!area) return;
    var on = direct || root.classList.contains("bh-all");
    area.readOnly = !on;
    area.setAttribute("inputmode", on ? "text" : "none");
    if (!on && document.activeElement === area) area.blur();
  }

  window.bhPhone = {
    /// Type into the terminal itself, as in a browser.
    direct: function (on) { direct = on; typing(); },
    // All of the hub's own buttons, as in a browser.
    all: function (on) {
      var was = root.classList.contains("bh-all");
      root.classList.toggle("bh-all", on);
      // The app tells every page its state: a list must keep its place.
      if (terminal && was && !on) window.scrollTo(0, 0);
      typing();
      fit();
    },
    keyboard: function (up) {
      root.classList.toggle("bh-kb", up);
      fit();
      if (up && terminal) window.scrollTo(0, 0);
    }
  };
  window.addEventListener("resize", fit);
  if (window.visualViewport) window.visualViewport.addEventListener("resize", fit);
  if (window.ResizeObserver) {
    var observer = new ResizeObserver(fit);
    [keys, document.getElementById("termmsg")].forEach(function (part) { if (part) observer.observe(part); });
  }
  typing();
  fit();
})();
"""#

    /// A one-finger swipe up or down on the terminal scrolls its history, with a glide after a flick. The hub's tmux
    /// has the mouse on, so xterm ignores a touch move: the swipe becomes wheel events, as a desktop sends. The
    /// Android app runs this same text: app-android/build.sh copies it into the APK.
    static let touchScroll = #"""
(function () {
  "use strict";
  var term = document.getElementById("term");
  if (!term || !/^\/terminals\/\d+$/.test(location.pathname) || window.bhScroll) return;
  var rest = 0, speed = 0, glide = 0, gliding = false, start = null, moving = false, at = 0;
  // More > Scroll speed: frame times while the terminal moves, and the time from a wheel event to the terminal's
  // next render. The native terminal measures the same two (ScrollMeter).
  var meter = null, ticking = 0;
  function keep(list, value) { list.push(value); if (list.length > 600) list.shift(); }
  function frame(now) {
    if (!meter) return;
    if (meter.last && (moving || gliding)) keep(meter.frames, (now - meter.last) / 1000);
    meter.last = now;
    if (meter.sentAt && now - meter.sentAt > 2000) meter.sentAt = 0; // no render: tmux had no older text
    ticking = requestAnimationFrame(frame);
  }
  function scroll(px) {
    var screen = term.querySelector(".xterm"), box = screen && screen.querySelector(".xterm-screen");
    if (!box) return;
    var row = screen.querySelector(".xterm-rows > div");
    // tmux moves 5 lines for each wheel report, xterm 1 line.
    var step = ((row && row.offsetHeight) || 17) * (screen.classList.contains("enable-mouse-events") ? 5 : 1);
    var place = box.getBoundingClientRect();
    rest += px;
    while (Math.abs(rest) >= step) {
      var older = rest > 0; // the finger moves down
      rest += older ? -step : step;
      if (meter && !meter.sentAt) meter.sentAt = performance.now();
      screen.dispatchEvent(new WheelEvent("wheel", { deltaY: older ? -1 : 1, deltaMode: 1, bubbles: true,
        cancelable: true, clientX: place.left + place.width / 2, clientY: place.top + place.height / 2 }));
    }
  }
  term.addEventListener("touchstart", function (e) {
    cancelAnimationFrame(glide);
    gliding = false;
    start = e.touches.length === 1 ? { x: e.touches[0].clientX, y: e.touches[0].clientY } : null;
    moving = false;
    rest = speed = 0;
    at = e.timeStamp;
  }, { capture: true, passive: true });
  term.addEventListener("touchmove", function (e) {
    if (!start || e.touches.length !== 1) { start = null; moving = false; return; }
    var t = e.touches[0], dx = t.clientX - start.x, dy = t.clientY - start.y;
    if (!moving) {
      if (Math.abs(dx) > 10 && Math.abs(dx) >= Math.abs(dy)) { start = null; return; }
      if (Math.abs(dy) < 10) return;
      moving = true;
    }
    e.preventDefault();
    e.stopPropagation(); // xterm must not take the move too
    start.y = t.clientY;
    speed = 0.7 * speed + 0.3 * dy / Math.max(1, e.timeStamp - at);
    at = e.timeStamp;
    scroll(dy);
  }, { capture: true, passive: false });
  term.addEventListener("touchend", function (e) {
    if (!moving) return;
    moving = false;
    start = null;
    if (e.timeStamp - at > 100) return; // the finger stopped before it left
    var then = performance.now();
    gliding = true;
    glide = requestAnimationFrame(function step(now) {
      scroll(speed * Math.min(now - then, 50)); // a page that was away must not jump on its return
      then = now;
      speed *= 0.95;
      if (Math.abs(speed) > 0.05) glide = requestAnimationFrame(step); else gliding = false;
    });
  }, { capture: true });
  window.bhScroll = scroll; // for the tests: a swipe of px, down is positive
  var rendered = false;
  window.bhMeter = {
    on: function (on) {
      if (on && !meter) {
        meter = { frames: [], latencies: [], last: 0, sentAt: 0 };
        ticking = requestAnimationFrame(frame);
        if (!rendered && window.bhTerm && window.bhTerm.onRender) {
          rendered = true;
          window.bhTerm.onRender(function () {
            if (meter && meter.sentAt) { keep(meter.latencies, (performance.now() - meter.sentAt) / 1000); meter.sentAt = 0; }
          });
        }
      }
      if (!on) { meter = null; cancelAnimationFrame(ticking); }
    },
    /// The same line as ScrollMeter.summary: { frames, latencies } in seconds, for the app to format.
    samples: function () { return meter ? JSON.stringify({ frames: meter.frames, latencies: meter.latencies }) : ""; }
  };
})();
"""#
}
