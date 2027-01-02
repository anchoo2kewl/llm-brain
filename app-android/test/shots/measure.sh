#!/usr/bin/env bash
# Measures the terminal's scroll in a running emulator at three window sizes, against the fake hub in stubhub.py:
# frame times (dumpsys gfxinfo) on two terminals (plain output and tmux), in two phases with their own reset: four
# slow drags (3 s each, as a person reads while the finger moves) and four flicks (the glide goes on after them).
# It works for any build of the app that opens a terminal with the "Show the terminal" button: the web view terminal
# (before the native one) and the native terminal. It starts the stub hub when none answers.
# Usage: measure.sh APK OUT LABEL. Writes OUT/perf-LABEL.txt.
set -euo pipefail
APK="$1"
OUT="$2"
LABEL="$3"
PKG=app.llmbrain.hub.mobile
HUB=http://127.0.0.1:18787
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"
REPORT="$OUT/perf-$LABEL.txt"

if ! curl -sf "$HUB/api/cluster/nodes" >/dev/null; then
  python3 "$HERE/stubhub.py" 18787 2>>"$OUT/stubhub-measure.log" &
  STUB=$!
  trap 'kill $STUB 2>/dev/null || true' EXIT
  for _ in $(seq 20); do curl -sf "$HUB/api/cluster/nodes" >/dev/null && break; sleep 0.5; done
fi
adb reverse tcp:18787 tcp:18787 >/dev/null

# Tap the first view whose text or content-desc is $1 (any case).
tap() {
  local xy=""
  for _ in 1 2 3 4 5; do
    adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 && adb exec-out cat /sdcard/ui.xml >"$OUT/ui-measure.xml" && break
    sleep 2
  done
  xy="$(python3 - "$1" "$OUT/ui-measure.xml" <<'EOF'
import re, sys, xml.etree.ElementTree as ET
want = sys.argv[1].lower()
for node in ET.parse(sys.argv[2]).iter("node"):
    if want in (node.get("text", "").lower(), node.get("content-desc", "").lower()):
        x1, y1, x2, y2 = map(int, re.findall(r"\d+", node.get("bounds")))
        print((x1 + x2) // 2, (y1 + y2) // 2)
        break
EOF
)"
  [ -n "$xy" ] || { echo "measure: no \"$1\" on the screen" >&2; return 1; }
  # shellcheck disable=SC2086 # two numbers
  adb shell input tap $xy
}

adb uninstall "$PKG" >/dev/null 2>&1 || true
adb install "$APK" >/dev/null
echo "# $LABEL: $(basename "$APK"), $(date -u +%Y-%m-%dT%H:%MZ)" >"$REPORT"
echo "size     phase       frames  janky%  p50ms p90ms p99ms  work p50/p90  draw p50/p90  issue p50/p90 ms (frames)  slow-issue gpu-p90" >>"$REPORT"
# One terminal at one size: a slow drag phase and a flick phase, each with its own frame table.
# Terminal 1 has plain output, so a drag moves the app's own history. Terminal 2 acts as the hub's tmux (mouse on):
# a drag sends wheel reports and tmux sends the moved lines. Every hub terminal is tmux.
phases() {
  local size="$1" term="$2" x="$3" top="$4" bottom="$5" wheels
  wheels="$(grep -c -F "ws wheel 2 " "$OUT/stubhub-measure.log" 2>/dev/null || true)"
  adb shell dumpsys gfxinfo "$PKG" reset >/dev/null
  for i in 1 2; do
    adb shell input swipe "$x" "$top" "$x" "$bottom" 3000  # a slow drag to older lines
    adb shell input swipe "$x" "$bottom" "$x" "$top" 3000  # and back
  done
  sleep 2
  adb shell dumpsys gfxinfo "$PKG" framestats >"$OUT/gfxinfo-$LABEL-$size-$term-drag.txt"
  python3 "$HERE/framestats.py" "$size" "$term-drag" "$OUT/gfxinfo-$LABEL-$size-$term-drag.txt" >>"$REPORT"
  if [ "$term" = tmux ]; then
    echo "         wheel reports in the drags: $(($(grep -c -F "ws wheel 2 " "$OUT/stubhub-measure.log" 2>/dev/null || true) - ${wheels:-0}))" >>"$REPORT"
  fi

  adb shell dumpsys gfxinfo "$PKG" reset >/dev/null
  for i in 1 2; do
    adb shell input swipe "$x" "$top" "$x" "$bottom" 80   # a flick: the glide goes on after the finger
    sleep 2
    adb shell input swipe "$x" "$bottom" "$x" "$top" 80
    sleep 2
  done
  sleep 2
  adb shell dumpsys gfxinfo "$PKG" framestats >"$OUT/gfxinfo-$LABEL-$size-$term-fling.txt"
  python3 "$HERE/framestats.py" "$size" "$term-fling" "$OUT/gfxinfo-$LABEL-$size-$term-fling.txt" >>"$REPORT"
}

# Open the app on the stub hub and the session `$1` (its row text).
open_session() {
  adb shell am force-stop "$PKG"
  adb shell pm clear "$PKG" >/dev/null
  adb shell am start -W -n "$PKG/.MainActivity" >/dev/null
  sleep 6
  tap "$HUB"
  sleep 5
  tap "$1"
  sleep 5
  tap "Show the terminal" || adb shell input keyevent KEYCODE_BACK # a session without a Reader opens in the terminal
  sleep 2
  tap "Hide" || true # the answer buttons of a question cover the top of the terminal: drags must start on the text
}

for size in 384x832 475x753 933x705; do
  w="${size%x*}"
  h="${size#*x}"
  adb shell wm density 320
  adb shell wm size "$((w * 2))x$((h * 2))"
  # The middle of the terminal, in pixels: 2 for each dp. Drags go up and down over 40% of the height.
  x=$w
  top=$((h * 2 * 30 / 100))
  bottom=$((h * 2 * 70 / 100))

  open_session "Fix the login redirect"
  sleep 12 # the 3000 lines arrive and draw
  [ -n "$(adb shell pidof "$PKG" | tr -d '\r')" ] || { echo "measure: the app is not running at $size" >&2; exit 1; }
  adb exec-out screencap -p >"$OUT/measure-$LABEL-$size.png"
  phases "$size" plain "$x" "$top" "$bottom"

  open_session "Database migration"
  sleep 6
  [ -n "$(adb shell pidof "$PKG" | tr -d '\r')" ] || { echo "measure: the app is not running at $size (tmux)" >&2; exit 1; }
  adb exec-out screencap -p >"$OUT/measure-$LABEL-$size-tmux.png"
  phases "$size" tmux "$x" "$top" "$bottom"
done
adb shell wm size reset
adb shell wm density reset
cat "$REPORT"
