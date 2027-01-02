#!/usr/bin/env bash
# Starts the Android app in a running emulator at three window sizes, against the fake hub in stubhub.py.
# Takes screenshots and fails when the app crashes, or when the native session list, the bar, the Reader, the
# native terminal (output, typing, the input bar, scroll, resize, wheel) or the shell rule (a shell opens in
# Terminal) does not work.
# Usage: run.sh APK OUT. The APK must contain assets/hubs.txt with http://127.0.0.1:18787 (build.sh PRESET_HUBS).
set -euo pipefail
APK="$1"
OUT="$2"
PKG=app.llmbrain.hub.mobile
HUB=http://127.0.0.1:18787
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"

python3 "$HERE/stubhub.py" 18787 2>>"$OUT/stubhub.log" &
STUB=$!
# The logcat is kept also when a step fails.
trap 'kill $STUB 2>/dev/null || true; adb logcat -d >"$OUT/logcat.txt" 2>&1 || true' EXIT
for _ in $(seq 20); do curl -sf "$HUB/api/cluster/nodes" >/dev/null && break; sleep 0.5; done
curl -sf "$HUB/api/cluster/nodes" >/dev/null

adb reverse tcp:18787 tcp:18787
adb install -r "$APK"

shot() { adb exec-out screencap -p >"$OUT/$1.png"; echo "shot $1.png"; }

# The UI as uiautomator sees it. A dump can fail while the screen changes, so try again.
ui() {
  for _ in 1 2 3 4 5; do
    if adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; then
      adb exec-out cat /sdcard/ui.xml >"$OUT/ui.xml"
      return 0
    fi
    sleep 2
  done
  echo "uiautomator dump failed" >&2
  return 1
}

# Tap the first view whose text is $1 (any case). Returns 1 when there is none.
tap() {
  ui || return 1
  local xy
  xy="$(python3 - "$1" "$OUT/ui.xml" <<'EOF'
import re, sys, xml.etree.ElementTree as ET
want = sys.argv[1].lower()
for node in ET.parse(sys.argv[2]).iter("node"):
    if want in (node.get("text", "").lower(), node.get("content-desc", "").lower()):
        x1, y1, x2, y2 = map(int, re.findall(r"\d+", node.get("bounds")))
        print((x1 + x2) // 2, (y1 + y2) // 2)
        break
EOF
)"
  [ -n "$xy" ] || return 1
  # shellcheck disable=SC2086 # two numbers
  adb shell input tap $xy
}

# True when a view has the text or content-desc $1 (any case), in the last dump.
has() {
  python3 - "$1" "$OUT/ui.xml" <<'EOF'
import sys, xml.etree.ElementTree as ET
want = sys.argv[1].lower()
sys.exit(0 if any(want in (n.get("text", "").lower(), n.get("content-desc", "").lower())
                  for n in ET.parse(sys.argv[2]).iter("node")) else 1)
EOF
}

fail() { echo "$1" >&2; exit 1; }

# The text that the terminal shows, from the last dump (the view gives it to accessibility).
screen_text() {
  python3 - "$OUT/ui.xml" <<'EOF'
import sys, xml.etree.ElementTree as ET
print("\n".join(n.get("text", "") for n in ET.parse(sys.argv[1]).iter("node") if n.get("content-desc") == "Terminal"))
EOF
}

# How many lines of the stub log contain $1.
count() { grep -c -F -- "$1" "$OUT/stubhub.log" || true; }

# Fails the job when the app is not running or the crash log names it.
alive() {
  local crash
  crash="$(adb logcat -d -b crash 2>/dev/null || true)"
  if grep -q "Process: $PKG" <<<"$crash" || grep -A3 "FATAL EXCEPTION" <<<"$crash" | grep -q "$PKG"; then
    echo "The app crashed ($1):" >&2
    echo "$crash" >&2
    exit 1
  fi
  if [ -z "$(adb shell pidof "$PKG" | tr -d '\r')" ]; then
    echo "The app is not running ($1)." >&2
    adb logcat -d | grep -E "AndroidRuntime|$PKG" | tail -40 >&2 || true
    exit 1
  fi
}

for size in 384x832 475x753 933x705; do
  w="${size%x*}"
  h="${size#*x}"
  # Density 320 is 2 px for each dp: whole pixels for each size.
  adb shell wm density 320
  adb shell wm size "$((w * 2))x$((h * 2))"
  adb shell wm size
  adb shell wm density
  # A fresh start each time: no saved open hub, so the hub list shows the preset hub.
  adb shell am force-stop "$PKG"
  adb shell pm clear "$PKG" >/dev/null
  adb logcat -c
  : >"$OUT/stubhub.log"
  adb shell am start -W -n "$PKG/.MainActivity"
  sleep 8
  alive "$size start"
  shot "$size-start"

  if ! tap "$HUB"; then
    echo "No saved hub button for $HUB on the start screen." >&2
    exit 1
  fi
  sleep 6
  alive "$size list"
  shot "$size-list"
  # The app starts on its native session list, from GET /api/terminals.
  grep -q "GET /api/terminals" "$OUT/stubhub.log" || fail "The app did not ask the stub hub for its sessions."
  ui
  ! grep -q "Cannot reach the hub" "$OUT/ui.xml" || fail "The session list cannot reach the stub hub."
  for want in "Sessions" "Needs you (1)" "Fix the login redirect" "Shell"; do
    has "$want" || fail "The session list has no \"$want\" at $size."
  done

  # A session opens in the Reader (the default mode), with the native bar above it.
  tap "Fix the login redirect" || fail "No row for the first session at $size."
  sleep 6
  alive "$size reader"
  shot "$size-reader"
  grep -q "GET /api/sessions/501/messages" "$OUT/stubhub.log" || fail "The Reader did not ask for messages."
  ui
  grep -q "The tests pass" "$OUT/ui.xml" || fail "The Reader does not show the stub's messages."
  ! has "Back to conversation" || fail "Console opened on its own."
  for want in "Switch session" "More"; do
    has "$want" || fail "The bar has no \"$want\" button at $size."
  done
  ! has "Reload" || fail "The old pill bar (Reload) is still there at $size."
  # The agent's question shows its answers as buttons. A tap presses the choice's key, and the buttons go.
  for want in "1. Yes, update them" "Adds two test cases for the new rule." "2. No" "3. Type something." "Hide the answers"; do
    has "$want" || fail "The answer panel has no \"$want\" at $size."
  done
  shot "$size-answers"
  tap "1. Yes, update them" || fail "No answer button at $size."
  sleep 2
  grep -q -F "keys 1 1" "$OUT/stubhub.log" || fail "The answer button did not press 1 at $size."
  ui
  ! has "1. Yes, update them" || fail "The answer panel stays after the answer at $size."
  # A send shows at once as a local bubble with one tick. The stub puts the text in the transcript 6 s later:
  # then the transcript row takes its place, with two ticks, and the text shows once.
  said="ship it $size"
  tap "Message the agent" || fail "No Reader input box at $size."
  sleep 1
  adb shell input text "ship%sit%s$size"
  tap "Send" || fail "No Reader Send button at $size."
  sleep 2
  grep -q -F "send 1 '$said'" "$OUT/stubhub.log" || fail "The Reader did not send its text at $size."
  ui
  grep -q -F "$said" "$OUT/ui.xml" && grep -q "✓ Sent" "$OUT/ui.xml" || fail "No local bubble with one tick at $size."
  ! has "Hide the keyboard" || fail "Keyboard stayed open after Send at $size."
  shot "$size-reader-sent"
  sleep 9
  ui
  grep -q "✓✓" "$OUT/ui.xml" && ! grep -q "✓ Sent" "$OUT/ui.xml" || fail "The transcript row did not take the bubble's place at $size."
  [ "$(grep -o -F "$said" "$OUT/ui.xml" | wc -l)" -eq 1 ] || fail "The sent text shows twice at $size."
  shot "$size-reader-seen"

  # Terminal: the native terminal on the hub's websocket, not the web page.
  tap "Show the terminal" || fail "No Terminal button at $size."
  sleep 8
  alive "$size terminal"
  shot "$size-terminal"
  grep -q -F "ws open 1 " "$OUT/stubhub.log" || fail "The terminal did not open the websocket /terminals/1/ws."
  ! grep -q -E "GET /terminals/1[ ?]" "$OUT/stubhub.log" || fail "The app loaded the web terminal page."
  ui
  has "Back to conversation" || fail "The bar has no text button on the terminal at $size."
  ! has "Escape" || fail "The key row starts open at $size."
  tap "Show terminal keys" || fail "No key toggle at $size."
  ui
  has "Escape" || fail "The key row did not open at $size."
  tap "Hide terminal keys" || fail "Cannot collapse the key row at $size."
  ui
  ! has "Escape" || fail "The key row stayed visible at $size."
  tap "Show terminal keys" || fail "Cannot reopen the key row at $size."
  ui
  # The key row fits the width: each key shows in full, or it is in the More keys menu.
  python3 - "$OUT/ui.xml" "$((w * 2))" <<'EOF2' || fail "The key row does not fit the width at $size."
import re, sys, xml.etree.ElementTree as ET
keys = ["Escape", "Control", "Up", "Down", "Enter", "Interrupt", "Tab", "Shift Tab", "Left", "Right", "Control D"]
nodes = list(ET.parse(sys.argv[1]).iter("node"))
width = int(sys.argv[2])  # the window in pixels (density 320: 2 px per dp)
least = 48 * 2 - 2        # a key is 48 dp or wider; uiautomator clips a key cut by the edge, so it is narrower
def box(desc):
    for n in nodes:
        if n.get("content-desc") == desc:
            return list(map(int, re.findall(r"-?\d+", n.get("bounds"))))
    return None
shown = hidden = 0
for k in keys:
    b = box(k)
    if b is None or b[2] <= b[0]:
        hidden += 1
    elif b[0] < 0 or b[2] > width or b[2] - b[0] < least:
        sys.exit(f"key {k} shows in part: {b}, width {width}")
    else:
        shown += 1
more = box("More keys")
if hidden and (more is None or more[0] < 0 or more[2] > width or more[2] - more[0] < least):
    sys.exit("keys are hidden, but there is no More keys button")
print(f"key row: {shown} keys, {hidden} in More")
EOF2
  screen_text | grep -q "STUB READY" || fail "The terminal does not show the stub's output at $size."
  # Type into the terminal: the stub echoes it.
  tap "Terminal" || fail "No terminal view at $size."
  sleep 2
  ui
  ! has "Escape" || fail "Opening the keyboard did not collapse the shortcuts at $size."
  tap "Hide the keyboard" || fail "Cannot dismiss the keyboard at $size."
  ui
  ! has "Hide the keyboard" || fail "Keyboard stayed open after dismiss at $size."
  tap "Terminal" || fail "Cannot focus the terminal again at $size."
  for attempt in 1 2 3; do
    ui
    if has "Hide the keyboard"; then break; fi
    [ "$attempt" -lt 3 ] || fail "Keyboard did not reopen before Enter at $size."
    sleep 1
  done
  adb shell input text "echo%sbrain"
  adb shell input keyevent KEYCODE_ENTER
  sleep 2
  grep -q -F "ws input 1 b'\\r'" "$OUT/stubhub.log" || fail "The stub did not get Enter from the terminal at $size."
  ui
  screen_text | grep -q "echo brain" || fail "The terminal does not show the typed text at $size."
  shot "$size-terminal-typed"
  ! has "Hide the keyboard" || fail "Keyboard stayed open after Enter at $size."
  # The input bar: the text, then Enter.
  tap "Draft" || fail "No draft button at $size."
  sleep 1
  adb shell input text "yes%splease"
  tap "Send" || fail "No Send button at $size."
  sleep 2
  grep -q -F "ws input 1 b'yes please'" "$OUT/stubhub.log" || fail "The input bar did not send its text at $size."
  ui
  has "Draft" || fail "The draft did not close at $size."
  # An open draft does not hide the terminal the next time, and its text stays.
  tap "Draft" || fail "No draft button at $size."
  sleep 1
  adb shell input text "later"
  tap "Back to conversation" || fail "No way back to the conversation from a draft at $size."
  sleep 3
  tap "Show the terminal" || fail "No Terminal button after a draft at $size."
  sleep 4
  tap "Resume draft" || fail "The draft stayed open over the terminal at $size."
  sleep 1
  tap "Send" || fail "No Send button on the resumed draft at $size."
  sleep 2
  grep -q -F "ws input 1 b'later'" "$OUT/stubhub.log" || fail "The draft lost its text at $size."
  # A drag on the terminal scrolls its history: the screen then shows older lines.
  ui
  before="$(screen_text | head -3)"
  adb shell input swipe "$w" "$((h * 2 * 30 / 100))" "$w" "$((h * 2 * 70 / 100))" 400
  sleep 2
  ui
  [ "$(screen_text | head -3)" != "$before" ] || fail "A drag did not scroll the terminal at $size."
  shot "$size-terminal-scrolled"
  # ESC[3J clears the history while the view is scrolled back: the view must go to the live screen, not crash.
  scrolled="$(screen_text | head -3)"
  [ "$(curl -sf "$HUB/stub/clear-history/1")" = '{"sent": 1}' ] || fail "The stub could not clear the history at $size."
  sleep 2
  alive "$size history cleared"
  ui
  [ "$(screen_text | head -3)" != "$scrolled" ] || fail "After the history was cleared, the terminal stays on old lines at $size."
  # More > Scroll speed: the meter's line shows frame times while the terminal moves.
  tap "More" || fail "No More button at $size."
  sleep 1
  tap "Scroll speed (on or off)" || fail "No Scroll speed in More at $size."
  sleep 1
  adb shell input swipe "$w" "$((h * 2 * 70 / 100))" "$w" "$((h * 2 * 30 / 100))" 400
  adb shell input swipe "$w" "$((h * 2 * 30 / 100))" "$w" "$((h * 2 * 70 / 100))" 100
  sleep 2
  ui
  grep -q "late of" "$OUT/ui.xml" || fail "The scroll speed line does not show at $size."
  python3 - "$OUT/ui.xml" <<'EOF' | sed "s/^/$size /" | tee -a "$OUT/scroll-speed.txt"
import sys, xml.etree.ElementTree as ET
print(next((n.get("text") for n in ET.parse(sys.argv[1]).iter("node") if "late of" in n.get("text", "")), ""))
EOF
  shot "$size-meter"
  tap "More" && sleep 1 && tap "Scroll speed (on or off)" # off again
  sleep 1

  # A shell always opens in Terminal: no Reader, and no Reader button.
  if [ "$w" -lt 600 ]; then
    adb shell input keyevent KEYCODE_BACK # back to the list
    sleep 3
    ui
    has "Needs you (1)" || fail "Back did not go to the session list at $size."
  fi
  # The shell row is last: on a short screen it is under the navigation bar until the list scrolls.
  # x: w/2 px is w/4 dp, inside the list on the wide layout too. Pixels are 2 for each dp.
  adb shell input swipe "$((w / 2))" "$((h * 3 / 2))" "$((w / 2))" "$((h / 2))" 400
  sleep 2
  tap "Shell" || fail "No row for the shell at $size."
  sleep 6
  alive "$size shell"
  shot "$size-shell"
  grep -q -F "ws open 3 " "$OUT/stubhub.log" || fail "The shell did not open its terminal."
  ui
  if has "Back to conversation" || has "Show the terminal"; then fail "The shell shows a text switch at $size."; fi

  # A fold or unfold only resizes: the terminal sends a resize and keeps its connection.
  opens="$(count "ws open 3 ")"
  resizes="$(count "ws resize 3 ")"
  adb shell wm size "$((h * 2))x$((w * 2))" # the other way round, as a fold changes the window
  sleep 4
  alive "$size turned"
  [ "$(count "ws resize 3 ")" -gt "$resizes" ] || fail "A new window size sent no resize at $size."
  [ "$(count "ws open 3 ")" = "$opens" ] || fail "A new window size opened the terminal again at $size."
  shot "$size-shell-turned"
  adb shell wm size "$((w * 2))x$((h * 2))"
  sleep 3

  # tmux on the hub has the mouse on: a drag sends wheel reports (stub terminal 2).
  if [ "$w" -lt 600 ]; then
    adb shell input keyevent KEYCODE_BACK
    sleep 3
  fi
  tap "Database migration" || fail "No row for the second session at $size."
  sleep 6
  ui
  ! has "Back to conversation" || fail "The previous console followed into a new session."
  tap "Show the terminal" || fail "No live terminal in the second session."
  sleep 4
  alive "$size tmux"
  adb shell input swipe "$w" "$((h * 2 * 30 / 100))" "$w" "$((h * 2 * 70 / 100))" 400
  sleep 2
  grep -q -F "ws wheel 2 " "$OUT/stubhub.log" || fail "A drag on a tmux terminal sent no wheel report at $size."
  shot "$size-tmux-scrolled"

  if [ "$w" = 384 ]; then
    # A long press selects: the Copy bar is a window of its own, so only the picture shows it.
    adb shell input swipe "$w" "$((h * 2 * 40 / 100))" "$w" "$((h * 2 * 40 / 100))" 900
    sleep 2
    alive "$size select"
    shot "$size-select"
    # A fold or turn while text is selected: the selection belongs to the old grid and must go, with no crash.
    adb shell wm size "$((h * 2))x$((w * 2))"
    sleep 3
    alive "$size select turned"
    adb shell wm size "$((w * 2))x$((h * 2))"
    sleep 3
    alive "$size select turned back"
    adb shell input tap "$w" "$((h * 2 * 60 / 100))" # a tap ends the selection
    sleep 1

    # The hub goes away and comes back: the terminal says so, then attaches again by itself.
    opens="$(count "ws open 2 ")"
    kill "$STUB"
    sleep 5
    ui
    grep -q "The hub is unreachable" "$OUT/ui.xml" || fail "No note when the hub went away at $size."
    shot "$size-hub-gone"
    python3 "$HERE/stubhub.py" 18787 2>>"$OUT/stubhub.log" &
    STUB=$!
    sleep 10
    [ "$(count "ws open 2 ")" -gt "$opens" ] || fail "The terminal did not attach again at $size."
    ui
    ! grep -q "The hub is unreachable" "$OUT/ui.xml" || fail "The note stayed after the hub came back at $size."
    alive "$size back"

    # Hub pages: the only web view. Its terminal links open the native terminal, not the web page.
    tap "More" || fail "No More button at $size."
    sleep 1
    tap "Hub pages" || fail "No Hub pages in More at $size."
    sleep 6
    grep -q "GET /workspace" "$OUT/stubhub.log" || fail "Hub pages did not load /workspace at $size."
    shot "$size-hub-pages"
    opens="$(count "ws open 1 ")"
    # The web view gives its links to accessibility a little later than it draws them.
    linked=no
    for _ in 1 2 3 4 5; do
      if tap "Open Fix the login redirect"; then linked=yes; break; fi
      sleep 3
    done
    [ "$linked" = yes ] || fail "No terminal link on the hub page at $size."
    sleep 6
    alive "$size link"
    [ "$(count "ws open 1 ")" -gt "$opens" ] || fail "A terminal link did not open the native terminal at $size."
    ! grep -q -E "GET /terminals/1[ ?]" "$OUT/stubhub.log" || fail "A terminal link loaded the web terminal page."
    shot "$size-from-hub-pages"
  fi
  cp "$OUT/stubhub.log" "$OUT/stubhub-$size.log"
  adb logcat -d >"$OUT/logcat-$size.txt" 2>&1 || true
done

adb shell wm size reset
adb shell wm density reset
echo "No crash at any size."
