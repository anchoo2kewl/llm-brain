package app.llmbrain.hub.mobile

/**
 * The script that the app runs on a hub terminal page: only the terminal and the hub's key row and input line show.
 * The hub's header, menus, tab bar and the rows above the terminal go: the app's own bar has them. The rules are
 * those of the iPhone app (app-ios PhonePage.main). This is a copy, not an extraction at build time: the iPhone
 * script also hides the key row and blocks typing in the terminal, because the iPhone has its own input box.
 * Android has none yet, so it keeps the hub's. The hub's content rules refuse a style element, so the rules go in
 * through a style sheet object.
 */
internal object HubPage {
    const val CHROME = """
(function () {
  "use strict";
  var root = document.documentElement;
  var term = document.getElementById("term");
  if (!term || !/^\/terminals\/\d+$/.test(location.pathname) || window.bhChrome) return;
  window.bhChrome = true;
  var on = "html.bh-term";
  var sheet = new CSSStyleSheet();
  sheet.replaceSync([
    on + " { --tabbar-h: 0px !important; --bar-h: 0px !important; }",
    ["header.bar", "a.skip", "nav.subtabs", ".tabbar", ".termtop", ".termbar", "main > p.mut.small"]
      .map(function (part) { return on + " " + part; }).join(", ") + " { display: none !important; }",
    on + " main.wrapw { margin: 0 !important; padding: 0 4px !important; max-width: none !important; }",
    on + " .term { height: var(--bh-term-h, 70vh) !important; min-height: 0 !important; margin: 0 !important;" +
      " border: 0 !important; border-radius: 0 !important; padding: 2px !important; }",
    on + " .keys { position: static !important; margin: 4px 0 !important; }",
    // The hub's editor pane: its button is in the hidden row, so a saved "editor open" must not take the space.
    on + " #termed { display: none !important; }",
    on + " .termsplit { grid-template-columns: 1fr !important; }",
    on + " .keyrow button, " + on + " .keys .line button { min-height: 44px !important; min-width: 44px !important; }"
  ].join("\n"));
  document.adoptedStyleSheets = Array.prototype.concat.call(Array.from(document.adoptedStyleSheets), sheet);
  root.classList.add("bh-term");
  var keys = document.getElementById("termkeys");

  // The terminal gets all the height that is left. It resizes itself when its box changes.
  function fit() {
    var height = window.visualViewport ? window.visualViewport.height : window.innerHeight;
    var above = term.getBoundingClientRect().top + window.scrollY;
    var note = document.getElementById("termmsg");
    var below = (keys ? keys.offsetHeight + 8 : 0) + (note ? note.offsetHeight : 0);
    var next = Math.max(64, Math.floor(height - above - below - 4)) + "px";
    if (root.style.getPropertyValue("--bh-term-h") !== next) root.style.setProperty("--bh-term-h", next);
  }
  window.addEventListener("resize", fit);
  if (window.visualViewport) window.visualViewport.addEventListener("resize", fit);
  if (window.ResizeObserver) {
    var observer = new ResizeObserver(fit);
    [keys, document.getElementById("termmsg")].forEach(function (part) { if (part) observer.observe(part); });
  }
  fit();
})();
"""
}
