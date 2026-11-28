#!/usr/bin/env bash
# Tests the address and link rules. It needs only a JDK.
set -euo pipefail
cd "$(dirname "$0")"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
javac -d "$tmp" src/app/llmbrain/hub/mobile/HubAddress.java test/HubAddressTest.java
java -cp "$tmp" HubAddressTest
