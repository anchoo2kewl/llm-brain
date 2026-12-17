#!/usr/bin/env bash
# Tests the parts of the iPhone app that need only Foundation: also the native terminal's stream and scroll rules.
# HubURL has its own tests in app-mac.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
. app-ios/core.sh
swiftc -o "$tmp/tests" "${CORE[@]}" app-ios/Sources/LinkPolicy.swift app-ios/Sources/PhonePage.swift app-ios/Sources/SessionBoard.swift app-ios/Sources/HubProbe.swift app-ios/Sources/SessionStore.swift app-ios/Sources/ReaderFeed.swift app-ios/Sources/Answers.swift app-ios/Sources/ReaderLinks.swift app-ios/Tests/main.swift
"$tmp/tests"
mkdir "$tmp/page"
cp app-ios/Tests/page.swift "$tmp/page/main.swift"
swiftc -o "$tmp/page-tests" app-ios/Sources/PhonePage.swift "$tmp/page/main.swift"
"$tmp/page-tests"
mkdir "$tmp/terminal"
cp app-ios/Tests/terminal.swift "$tmp/terminal/main.swift"
swiftc -o "$tmp/terminal-tests" "${CORE[@]}" app-ios/Sources/TerminalWire.swift app-ios/Sources/TerminalLink.swift \
  app-ios/Sources/LinkPolicy.swift \
  "$tmp/terminal/main.swift"
"$tmp/terminal-tests"
mkdir "$tmp/echo"
cp app-ios/Tests/echo.swift "$tmp/echo/main.swift"
swiftc -o "$tmp/echo-tests" "${CORE[@]}" app-ios/Sources/ReaderFeed.swift app-ios/Sources/ReaderEcho.swift \
  app-ios/Sources/TerminalWire.swift app-ios/Sources/LinkPolicy.swift "$tmp/echo/main.swift"
"$tmp/echo-tests"
mkdir "$tmp/answers"
cp app-ios/Tests/answers.swift "$tmp/answers/main.swift"
swiftc -o "$tmp/answer-tests" "${CORE[@]}" app-ios/Sources/SessionBoard.swift app-ios/Sources/Answers.swift "$tmp/answers/main.swift"
"$tmp/answer-tests"
