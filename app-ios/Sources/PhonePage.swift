import Foundation

/// What the iPhone app changes on the hub's own pages. It needs no change on the hub.
enum PhonePage {
    /// The text size is the web view's page zoom. The hub's terminal uses 12 points at zoom 1.
    static let defaultZoom = 1.35
    static let zoomRange = 0.9...2.4

    /// True for a full keyboard at the bottom of the screen. A hardware keyboard shows only a thin bar, and an
    /// iPad's floating keyboard is narrow: the menus stay for both.
    static func keyboardCovers(top: Double, width: Double, screenWidth: Double, screenHeight: Double) -> Bool {
        screenHeight - top > 120 && width >= screenWidth * 0.9
    }

    static func zoom(_ value: Double, steps: Int) -> Double {
        let next = ((value + 0.15 * Double(steps)) * 100).rounded() / 100
        return min(max(next, zoomRange.lowerBound), zoomRange.upperBound)
    }

    /// The app adds this script to each page. With the keyboard up, the hub's bottom menu goes, and a terminal page
    /// keeps only the terminal and one row of keys. With the keyboard down, a terminal page keeps all its buttons. The hub's content rules refuse a style
    /// element, so the rules go in through a style sheet object.
    static let script = #"""
(function () {
  "use strict";
  var root = document.documentElement;
  var term = document.getElementById("term");
  var terminal = !!term && /^\/terminals\/\d+$/.test(location.pathname);
  var sheet = new CSSStyleSheet();
  sheet.replaceSync([
    // With the keyboard up, the hub's bottom menu goes.
    "html.bh-kb { --tabbar-h: 0px !important; }",
    "html.bh-kb .tabbar { display: none !important; }",
    // A terminal page: no site header (the app has its own bar) and each group of buttons on one row.
    "html.bh-term { --bar-h: 0px !important; }",
    "html.bh-term header.bar, html.bh-term a.skip, html.bh-term .termtop .eyebrow," +
      " html.bh-term main > p.mut.small { display: none !important; }",
    "html.bh-term main.wrapw { margin: 0 !important; padding: 0 4px !important; max-width: none !important; }",
    "html.bh-term .termtop { margin: 0 !important; padding: 0 !important; }",
    "html.bh-term .termtop h1 { font-size: 15px !important; margin: 2px 0 !important; white-space: nowrap;" +
      " overflow: hidden; text-overflow: ellipsis; max-width: 92vw; }",
    "html.bh-term .termbar, html.bh-term .keys .quick { flex-wrap: nowrap !important; overflow-x: auto !important; }",
    "html.bh-term .termbar > *, html.bh-term .keys .quick > * { flex: none !important; }",
    "html.bh-term .term { height: var(--bh-term-h, 60vh) !important; min-height: 0 !important; margin: 0 !important;" +
      " border: 0 !important; border-radius: 0 !important; padding: 2px !important; }",
    "html.bh-term .keys { margin: 0 !important; padding: 4px 2px !important; gap: 4px !important; }",
    "html.bh-term .keyrow button { min-height: 44px !important; min-width: 48px !important; }",
    // A terminal page with the keyboard up: the terminal and one row of keys. The line to send stays while in use.
    "html.bh-term.bh-kb .termtop, html.bh-term.bh-kb .termbar, html.bh-term.bh-kb .keys .quick," +
      " html.bh-term.bh-kb:not(.bh-line) .keys .line { display: none !important; }",
    "html.bh-term.bh-kb .keys { bottom: 0 !important; }"
  ].join("\n"));
  document.adoptedStyleSheets = Array.prototype.concat.call(Array.from(document.adoptedStyleSheets), sheet);
  if (terminal) root.classList.add("bh-term");
  var keys = document.getElementById("termkeys");

  // The terminal gets all the height that the keys leave. It resizes itself when its box changes.
  function fit() {
    if (!terminal) return;
    var height = window.visualViewport ? window.visualViewport.height : window.innerHeight;
    var above = term.getBoundingClientRect().top + window.scrollY;
    var menu = document.querySelector(".tabbar");
    var below = (keys ? keys.offsetHeight : 0) + (menu ? menu.offsetHeight : 0);
    // Never taller than the room that is left, or the keys would cover the prompt.
    var next = Math.max(64, Math.floor(height - above - below - 4)) + "px";
    if (root.style.getPropertyValue("--bh-term-h") !== next) root.style.setProperty("--bh-term-h", next);
  }

  // Not :focus-within. A tap on Send can take the focus first, and the line would go before the tap lands.
  document.addEventListener("focusin", function (event) {
    root.classList.toggle("bh-line", !!(event.target.closest && event.target.closest(".keys .line")));
  });

  window.bhPhone = {
    keyboard: function (up) {
      if (!up) root.classList.remove("bh-line");
      root.classList.toggle("bh-kb", up);
      fit();
      if (up && terminal) window.scrollTo(0, 0);
    }
  };
  window.addEventListener("resize", fit);
  if (window.visualViewport) window.visualViewport.addEventListener("resize", fit);
  if (keys && window.ResizeObserver) new ResizeObserver(fit).observe(keys);
  fit();
})();
"""#
}
