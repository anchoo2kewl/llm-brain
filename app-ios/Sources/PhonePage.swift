import Foundation

/// What the iPhone app changes on the hub's own pages. It needs no change on the hub.
enum PhonePage {
    /// The text size is the web view's page zoom. The hub's terminal uses 12 points at zoom 1.
    static let defaultZoom = 1.35
    static let zoomRange = 0.9...2.4

    /// A hub page that shows one terminal.
    static func isTerminal(_ url: URL?) -> Bool {
        guard let path = url?.path else { return false }
        return path.range(of: "^/terminals/[0-9]+$", options: .regularExpression) != nil
    }

    /// True for a full keyboard over the window. `height` and `width` are the part of the window it covers. A
    /// hardware keyboard shows only a thin bar, and an iPad's floating keyboard is narrow: the menus stay for both.
    static func keyboardCovers(height: Double, width: Double, windowWidth: Double) -> Bool {
        height > 120 && width >= windowWidth * 0.9
    }

    static func zoom(_ value: Double, steps: Int) -> Double {
        let next = ((value + 0.15 * Double(steps)) * 100).rounded() / 100
        return min(max(next, zoomRange.lowerBound), zoomRange.upperBound)
    }

    /// The app adds this script to each page. A terminal page shows the terminal and one row of keys; the app can
    /// add the reply line, or all of the hub's buttons. With the keyboard up, the hub's menus go. The hub's content
    /// rules refuse a style element, so the rules go in through a style sheet object.
    static let script = #"""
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
    // A terminal page: the terminal and one row of keys. The app has its own thin bar above them.
    compact + " { --tabbar-h: 0px !important; --bar-h: 0px !important; }",
    ["header.bar", "a.skip", ".tabbar", ".termtop", ".termbar", "main > p.mut.small", ".keys .quick", ".keys .line"]
      .map(function (part) { return compact + " " + part; }).join(", ") + " { display: none !important; }",
    compact + " main.wrapw { margin: 0 !important; padding: 0 !important; max-width: none !important; }",
    compact + " .term { height: var(--bh-term-h, 70vh) !important; min-height: 0 !important; margin: 0 !important;" +
      " border: 0 !important; border-radius: 0 !important; padding: 2px !important; }",
    compact + " .keys { bottom: 0 !important; margin: 0 !important; padding: 4px 2px !important; gap: 4px !important; }",
    "html.bh-term .keyrow button { min-height: 44px !important; min-width: 44px !important; padding: 4px 8px !important; }"
  ].concat(
    // The keys that an agent needs most come first, so they show without a swipe.
    ["esc", "up", "down", "enter", "ctrlc", "tab"].map(function (key, place) {
      return "html.bh-term .keyrow [data-key=" + key + "] { order: " + (place - 10) + "; }";
    })
  ).concat([
    // Reply: the quick replies and the line to type or dictate, each on one row.
    "html.bh-term.bh-reply .keys .quick { display: flex !important; flex-wrap: nowrap !important; overflow-x: auto !important; }",
    "html.bh-term.bh-reply .keys .quick > * { flex: none !important; }",
    "html.bh-term.bh-reply .keys .line { display: flex !important; }",
    // Keyboard up on a terminal page. The line to send stays while in use.
    "html.bh-term.bh-kb .termtop, html.bh-term.bh-kb .termbar, html.bh-term.bh-kb header.bar," +
      " html.bh-term.bh-kb .keys .quick { display: none !important; }",
    "html.bh-term.bh-kb:not(.bh-line) .keys .line { display: none !important; }"
  ]).join("\n"));
  document.adoptedStyleSheets = Array.prototype.concat.call(Array.from(document.adoptedStyleSheets), sheet);
  if (terminal) root.classList.add("bh-term");
  var keys = document.getElementById("termkeys");
  var interrupt = keys && keys.querySelector("[data-key=ctrlc]");
  if (interrupt) {
    interrupt.textContent = "\u2303C";
    interrupt.setAttribute("aria-label", "Interrupt the agent");
  }

  // The terminal gets all the height that the keys leave. It resizes itself when its box changes.
  function fit() {
    if (!terminal || root.classList.contains("bh-all")) return;
    var height = window.visualViewport ? window.visualViewport.height : window.innerHeight;
    var above = term.getBoundingClientRect().top + window.scrollY;
    var note = document.getElementById("termmsg");
    var below = (keys ? keys.offsetHeight : 0) + (note ? note.offsetHeight : 0);
    // Never taller than the room that is left, or the keys would cover the prompt.
    var next = Math.max(64, Math.floor(height - above - below - 4)) + "px";
    if (root.style.getPropertyValue("--bh-term-h") !== next) root.style.setProperty("--bh-term-h", next);
  }

  // Not :focus-within. A tap on Send can take the focus first, and the line would go before the tap lands.
  document.addEventListener("focusin", function (event) {
    root.classList.toggle("bh-line", !!(event.target.closest && event.target.closest(".keys .line")));
  });

  window.bhPhone = {
    // The quick replies and the typing line.
    reply: function (on) { root.classList.toggle("bh-reply", on); fit(); },
    // All of the hub's own buttons, as in a browser.
    all: function (on) {
      var was = root.classList.contains("bh-all");
      root.classList.toggle("bh-all", on);
      // The app tells every page its state: a list must keep its place.
      if (terminal && was && !on) window.scrollTo(0, 0);
      fit();
    },
    keyboard: function (up) {
      if (!up) root.classList.remove("bh-line");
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
  fit();
})();
"""#
}
