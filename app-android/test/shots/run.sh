#!/usr/bin/env bash
# Starts the Android app in a running emulator at three window sizes, against the fake hub in stubhub.py.
# Takes screenshots and fails when the app crashes, or when the native session list, the bar, the Reader, the
# terminal page or the shell rule (a shell opens in Terminal) does not work.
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
  for want in "Show the terminal" "Switch session" "More"; do
    has "$want" || fail "The bar has no \"$want\" button at $size."
  done
  ! has "Reload" || fail "The old pill bar (Reload) is still there at $size."

  # Terminal: the hub's terminal page, with its own header and menus hidden.
  tap "Show the terminal" || fail "No Terminal button at $size."
  sleep 6
  alive "$size terminal"
  shot "$size-terminal"
  grep -q "GET /terminals/1" "$OUT/stubhub.log" || fail "The app did not load the terminal page /terminals/1."
  ui
  has "Show the Reader" || fail "The bar has no Reader button on the terminal at $size."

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
  grep -q "GET /terminals/3" "$OUT/stubhub.log" || fail "The shell did not open its terminal page."
  ui
  if has "Show the Reader" || has "Show the terminal"; then fail "The shell shows a Reader switch at $size."; fi
  cp "$OUT/stubhub.log" "$OUT/stubhub-$size.log"
  adb logcat -d >"$OUT/logcat-$size.txt" 2>&1 || true
done

adb shell wm size reset
adb shell wm density reset
echo "No crash at any size."
