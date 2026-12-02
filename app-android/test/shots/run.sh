#!/usr/bin/env bash
# Starts the Android app in a running emulator at three window sizes, against the fake hub in stubhub.py.
# Takes screenshots and fails when the app crashes or does not load the hub's pages.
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
  sleep 8
  alive "$size hub"
  shot "$size-hub"
  grep -q "GET /workspace" "$OUT/stubhub.log" || { echo "The app did not load /workspace from the stub hub." >&2; exit 1; }
  ui
  if grep -q "Cannot reach the hub" "$OUT/ui.xml" || ! grep -qi 'text="Reload"' "$OUT/ui.xml"; then
    echo "The hub page is not open." >&2
    exit 1
  fi

  # A terminal page opens the Reader (the default mode). The link is in the stub's workspace page.
  if tap "Open Fix the login redirect"; then
    sleep 8
    alive "$size reader"
    shot "$size-reader"
    grep -q "GET /api/sessions/501/messages" "$OUT/stubhub.log" || { echo "The Reader did not ask for messages." >&2; exit 1; }
    ui
    grep -q "The tests pass" "$OUT/ui.xml" || { echo "The Reader does not show the stub's messages." >&2; exit 1; }
  else
    echo "No terminal link in the web view at $size." >&2
    exit 1
  fi
  cp "$OUT/stubhub.log" "$OUT/stubhub-$size.log"
  adb logcat -d >"$OUT/logcat-$size.txt" 2>&1 || true
done

adb shell wm size reset
adb shell wm density reset
echo "No crash at any size."
