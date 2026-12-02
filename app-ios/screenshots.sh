#!/usr/bin/env bash
# Takes screenshots of the iPhone app in the iOS simulator, with a fake hub on loopback (Tests/shots). It needs
# Xcode, jq and python3. The pictures go to app-ios/dist/shots. Usage: app-ios/screenshots.sh [device name]
set -euo pipefail
cd "$(dirname "$0")/.."
DEVICE="${1:-iPhone}"
PORT=18787
OUT=app-ios/dist/shots

SIMULATOR=1 app-ios/build.sh >/dev/null
APP=app-ios/dist/Payload/BrainHub.app
echo "http://127.0.0.1:$PORT" >"$APP/hubs.txt"
codesign --force --sign - "$APP"

# A new simulator each time: one that has the app already keeps its saved hubs, which can be real ones.
runtime="$(xcrun simctl list runtimes available -j | jq -r '[.runtimes[] | select(.platform == "iOS")] | last')"
type="$(jq -r --arg d "$DEVICE" '[.supportedDeviceTypes[] | select(.name | startswith($d))] | last | .identifier // empty' <<<"$runtime")"
[ -n "$type" ] || { echo "no simulator type named $DEVICE" >&2; exit 1; }
udid="$(xcrun simctl create brainhub-shots "$type" "$(jq -r .identifier <<<"$runtime")")"

python3 app-ios/Tests/shots/stubhub.py "$PORT" &
hub=$!
trap 'kill "$hub" 2>/dev/null || true; xcrun simctl shutdown "$udid" 2>/dev/null || true; xcrun simctl delete "$udid" || true' EXIT

xcrun simctl bootstatus "$udid" -b
xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3
xcrun simctl install "$udid" "$APP"
mkdir -p "$OUT"
shot() { sleep "$2"; xcrun simctl io "$udid" screenshot "$OUT/$1.png"; }

xcrun simctl launch "$udid" app.llmbrain.hub.mobile
shot sessions 8

# The native terminal of a session, then three scripted flicks with the meter on (the fake hub acts as tmux).
xcrun simctl terminate "$udid" app.llmbrain.hub.mobile
data="$(xcrun simctl get_app_container "$udid" app.llmbrain.hub.mobile data)"
rm -f "$data/Documents/scroll-speed.txt"
xcrun simctl launch "$udid" app.llmbrain.hub.mobile -openTerminal 41 -readerMode NO -scrollSelfTest YES
shot terminal 6
for _ in $(seq 30); do [ -s "$data/Documents/scroll-speed.txt" ] && break; sleep 1; done
shot terminal-scrolled 0
if [ -s "$data/Documents/scroll-speed.txt" ]; then
  cp "$data/Documents/scroll-speed.txt" "$OUT/scroll-speed-simulator.txt"
  echo "Native terminal in the simulator: $(cat "$OUT/scroll-speed-simulator.txt")"
else
  echo "The scroll self test wrote no result." >&2
fi
ls -l "$OUT"
