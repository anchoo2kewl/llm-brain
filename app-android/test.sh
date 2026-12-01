#!/usr/bin/env bash
# Tests the address and link rules and the edge swipe. It needs only a JDK.
set -euo pipefail
cd "$(dirname "$0")"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
javac -d "$tmp" src/app/llmbrain/hub/mobile/HubAddress.java src/app/llmbrain/hub/mobile/EdgeSwipe.java test/HubAddressTest.java \
  test/EdgeSwipeTest.java
java -cp "$tmp" HubAddressTest
java -cp "$tmp" EdgeSwipeTest
