#!/usr/bin/env bash
# Builds a signed APK with the Android SDK command-line tools. No Gradle. The libraries: the Kotlin standard library
# and the pinned jars of deps.sh (the Termux terminal emulator and renderer, OkHttp and Okio).
# Needs: ANDROID_HOME, a JDK, jq, curl and unzip (kotlin.sh gets the Kotlin compiler, deps.sh the libraries).
# Signing: KEYSTORE (a PKCS12 file with the key "brainhub") and KEYSTORE_PASSWORD.
# ALLOW_TEST_KEY=1 signs with a new throwaway key. Android cannot update such a build.
set -euo pipefail
cd "$(dirname "$0")"
. ./kotlin.sh
. ./deps.sh

VERSION="$(jq -r .version ../app/src-tauri/tauri.conf.json)"
IFS=. read -r major minor patch <<<"${VERSION%%-*}"
CODE=$((major * 1000000 + minor * 1000 + patch))
SDK="${ANDROID_HOME:?set ANDROID_HOME to the Android SDK}"
TOOLS="$(find "$SDK/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)"
PLATFORM="$SDK/platforms/android-35/android.jar"
OUT=dist
WORK="$OUT/work"

rm -rf "$OUT"
mkdir -p "$WORK/res/mipmap-xxxhdpi" "$WORK/classes" "$WORK/dex" "$WORK/gen"
cp -R res/. "$WORK/res/"
cp ../app/src-tauri/icons/icon.png "$WORK/res/mipmap-xxxhdpi/ic_launcher.png"
mkdir -p "$WORK/assets"
find src res AndroidManifest.xml build.sh deps.sh kotlin.sh ../app/src-tauri/icons/icon.png -type f -print0 | LC_ALL=C sort -z | xargs -0 cat | shasum -a 256 | cut -c1-12 > "$WORK/assets/client-build.txt"
# PRESET_HUBS: hubs.txt for a test build (the emulator job). A build with the release key never gets one.
if [ -n "${PRESET_HUBS:-}" ] && [ -z "${KEYSTORE:-}" ]; then printf '%s\n' "$PRESET_HUBS" >"$WORK/assets/hubs.txt"; fi
# The native screens use the hub's JetBrains Mono, as the iPhone app does. Its licence (OFL) goes with it.
cp ../hub/internal/web/static/fonts/JetBrainsMonoNerdFont-Regular.ttf "$WORK/assets/JetBrainsMono-Regular.ttf"
cp ../hub/internal/web/static/fonts/JetBrainsMonoNerdFont-Bold.ttf "$WORK/assets/JetBrainsMono-Bold.ttf"
cp ../hub/internal/web/static/fonts/OFL.txt "$WORK/assets/JetBrainsMono-OFL.txt"

"$TOOLS/aapt2" compile --dir "$WORK/res" -o "$WORK/res.zip"
"$TOOLS/aapt2" link -I "$PLATFORM" --manifest AndroidManifest.xml --java "$WORK/gen" \
  --min-sdk-version 29 --target-sdk-version 35 --version-code "$CODE" --version-name "$VERSION" \
  -A "$WORK/assets" -o "$WORK/unsigned.apk" "$WORK/res.zip"
# R.java is the only Java file: aapt2 makes it in the work folder. The app's own code is Kotlin.
find "$WORK/gen" -name '*.java' -print0 | xargs -0 javac -source 11 -target 11 -classpath "$PLATFORM" -d "$WORK/classes"
find src -name '*.kt' -print0 | xargs -0 "$KOTLINC" -jvm-target 11 -no-jdk -no-reflect -classpath "$PLATFORM:$WORK/classes:$DEPS_JARS" \
  -d "$WORK/classes"
IFS=: read -r -a dep_jars <<<"$DEPS_JARS"
find "$WORK/classes" -name '*.class' -print0 | xargs -0 "$TOOLS/d8" --release --lib "$PLATFORM" --min-api 29 --output "$WORK/dex" \
  "$KOTLIN_STDLIB" "${dep_jars[@]}"
(cd "$WORK/dex" && zip -q ../unsigned.apk classes*.dex)
"$TOOLS/zipalign" -f -p 4 "$WORK/unsigned.apk" "$WORK/aligned.apk"

NAME="BrainHub-android-$VERSION.apk"
if [ -z "${KEYSTORE:-}" ]; then
  [ "${ALLOW_TEST_KEY:-}" = 1 ] || { echo "no signing key: set KEYSTORE and KEYSTORE_PASSWORD" >&2; exit 1; }
  KEYSTORE="$WORK/test.p12"
  export KEYSTORE_PASSWORD="test-only"
  keytool -genkeypair -keystore "$KEYSTORE" -storetype PKCS12 -storepass:env KEYSTORE_PASSWORD -alias brainhub \
    -keyalg RSA -keysize 2048 -validity 30 -dname "CN=throwaway test key" 2>/dev/null
  NAME="BrainHub-android-$VERSION-testkey.apk"
fi
"$TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-type PKCS12 --ks-pass env:KEYSTORE_PASSWORD --ks-key-alias brainhub \
  --v4-signing-enabled false --out "$OUT/$NAME" "$WORK/aligned.apk"
"$TOOLS/apksigner" verify --print-certs "$OUT/$NAME"
"$TOOLS/aapt2" dump badging "$OUT/$NAME" | grep -E "^(package|sdkVersion|targetSdkVersion|uses-permission)"
rm -rf "$WORK"
ls -l "$OUT"
