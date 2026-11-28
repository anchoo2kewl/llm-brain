#!/usr/bin/env bash
# Tests the parts of the iPhone app that need only Foundation. HubURL has its own tests in app-mac.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -o "$tmp/tests" app-mac/Sources/BrainHubCore/HubURL.swift app-mac/Sources/BrainHubCore/RoutePick.swift app-ios/Sources/LinkPolicy.swift app-ios/Sources/PhonePage.swift app-ios/Tests/main.swift
"$tmp/tests"
mkdir "$tmp/page"
cp app-ios/Tests/page.swift "$tmp/page/main.swift"
swiftc -o "$tmp/page-tests" app-ios/Sources/PhonePage.swift "$tmp/page/main.swift"
"$tmp/page-tests"
