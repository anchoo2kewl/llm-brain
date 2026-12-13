#!/usr/bin/env bash
# Tests the address and link rules, the edge swipe, the Reader's page rules, the session list's rules and the
# native terminal's rules. It needs a JDK; kotlin.sh gets kotlinc.
set -euo pipefail
cd "$(dirname "$0")"
# The app is all Kotlin. dist/ holds only build output, such as the R.java that aapt2 makes.
java_files="$(find . -path ./dist -prune -o -name '*.java' -print)"
if [ -n "$java_files" ]; then
  echo "app-android must have no .java files. Write these in Kotlin:" >&2
  echo "$java_files" >&2
  exit 1
fi
. ./kotlin.sh
. ./deps.sh
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
"$KOTLINC" -jvm-target 11 -classpath "$DEPS_JARS" -d "$tmp" src/app/llmbrain/hub/mobile/HubAddress.kt src/app/llmbrain/hub/mobile/EdgeSwipe.kt \
  src/app/llmbrain/hub/mobile/ReaderFeed.kt src/app/llmbrain/hub/mobile/SessionBoard.kt src/app/llmbrain/hub/mobile/TerminalRules.kt src/app/llmbrain/hub/mobile/ScrollMeter.kt \
  src/app/llmbrain/hub/mobile/TerminalRowStore.kt \
  src/app/llmbrain/hub/mobile/Outbox.kt \
  test/HubAddressTest.kt test/EdgeSwipeTest.kt test/ReaderFeedTest.kt test/SessionBoardTest.kt test/TerminalRulesTest.kt test/OutboxTest.kt test/TerminalRowStoreTest.kt test/TerminalBufferLinksTest.kt
java -cp "$tmp:$KOTLIN_STDLIB" HubAddressTest
java -cp "$tmp:$KOTLIN_STDLIB" EdgeSwipeTest
java -cp "$tmp:$KOTLIN_STDLIB" app.llmbrain.hub.mobile.ReaderFeedTest
java -cp "$tmp:$KOTLIN_STDLIB" app.llmbrain.hub.mobile.SessionBoardTest
java -cp "$tmp:$KOTLIN_STDLIB" app.llmbrain.hub.mobile.TerminalRulesTest
java -cp "$tmp:$KOTLIN_STDLIB" app.llmbrain.hub.mobile.OutboxTest
java -cp "$tmp:$KOTLIN_STDLIB" app.llmbrain.hub.mobile.TerminalRowStoreTest
java -cp "$tmp:$KOTLIN_STDLIB:$DEPS_JARS" app.llmbrain.hub.mobile.TerminalBufferLinksTest
