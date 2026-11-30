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

python3 app-ios/Tests/shots/stubhub.py "$PORT" &
hub=$!
trap 'kill "$hub" 2>/dev/null || true' EXIT

udid="$(xcrun simctl list devices available -j | jq -r --arg d "$DEVICE" \
  '[.devices[][] | select(.name | startswith($d))][0].udid // empty')"
[ -n "$udid" ] || { echo "no simulator named $DEVICE" >&2; xcrun simctl list devices available >&2; exit 1; }
xcrun simctl bootstatus "$udid" -b
xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3
xcrun simctl install "$udid" "$APP"
mkdir -p "$OUT"
shot() { sleep "$2"; xcrun simctl io "$udid" screenshot "$OUT/$1.png"; }

xcrun simctl launch "$udid" app.llmbrain.hub.mobile
shot sessions 8
ls -l "$OUT"
