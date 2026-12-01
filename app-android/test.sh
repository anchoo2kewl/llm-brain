#!/usr/bin/env bash
# Tests the address and link rules, the edge swipe and the Reader's page rules. It needs only a JDK.
set -euo pipefail
cd "$(dirname "$0")"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
javac -d "$tmp" src/app/llmbrain/hub/mobile/HubAddress.java src/app/llmbrain/hub/mobile/EdgeSwipe.java test/HubAddressTest.java \
  test/EdgeSwipeTest.java src/app/llmbrain/hub/mobile/ReaderFeed.java test/ReaderFeedTest.java
java -cp "$tmp" HubAddressTest
java -cp "$tmp" EdgeSwipeTest
java -cp "$tmp" app.llmbrain.hub.mobile.ReaderFeedTest
