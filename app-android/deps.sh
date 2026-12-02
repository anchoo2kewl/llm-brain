# The pinned libraries: the Termux terminal emulator and renderer (Apache 2.0, see THIRD_PARTY.md), OkHttp and Okio.
# build.sh sources this file. It downloads each file once into DEPS_CACHE, checks its SHA-256, and sets DEPS_JARS
# (the class jars, with ":" between them). An AAR gives only its classes.jar: the app uses no AAR resource and no
# native library.
# Needs: curl, unzip, and sha256sum or shasum.
JITPACK=https://jitpack.io/com/github/termux/termux-app
MAVEN=https://repo1.maven.org/maven2
# name|url|sha256
DEPS_PINNED="
terminal-emulator-v0.118.3.aar|$JITPACK/terminal-emulator/v0.118.3/terminal-emulator-v0.118.3.aar|cbb915c4d7c51883f85397b46b74bf4b82fd32a8bbf0baeba1e0bc6d990d3e8a
terminal-view-v0.118.3.aar|$JITPACK/terminal-view/v0.118.3/terminal-view-v0.118.3.aar|adb476c5002fa4a1c99f324d9e3b48846e0cb132434e9000d065f8a8f3aea441
okhttp-4.12.0.jar|$MAVEN/com/squareup/okhttp3/okhttp/4.12.0/okhttp-4.12.0.jar|b1050081b14bb7a3a7e55a4d3ef01b5dcfabc453b4573a4fc019767191d5f4e0
okio-jvm-3.6.0.jar|$MAVEN/com/squareup/okio/okio-jvm/3.6.0/okio-jvm-3.6.0.jar|67543f0736fc422ae927ed0e504b98bc5e269fda0d3500579337cb713da28412
"

deps_sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

deps_cache="${DEPS_CACHE:-$HOME/.cache/brainhub-deps}"
DEPS_JARS=""
while IFS='|' read -r deps_name deps_url deps_want; do
  [ -n "$deps_name" ] || continue
  # The folder name holds the checksum: a new pin never uses an old download.
  deps_dir="$deps_cache/$deps_name-${deps_want:0:16}"
  if [ -L "$deps_dir" ] && [ ! -e "$deps_dir" ]; then
    rm -f "$deps_dir" # a link whose folder is gone (a cleaned cache) would make every later ln -sn fail
  fi
  if [ ! -f "$deps_dir/classes.jar" ]; then
    # Each run downloads into its own folder: two runs at the same time cannot spoil each other's files.
    mkdir -p "$deps_cache"
    deps_tmp="$(mktemp -d "$deps_cache/.tmp.XXXXXX")"
    curl -fsSL --retry 3 -o "$deps_tmp/$deps_name" "$deps_url" ||
      { rm -rf "$deps_tmp"; echo "The download of $deps_name failed. Stop." >&2; exit 1; }
    deps_got="$(deps_sha256 "$deps_tmp/$deps_name")"
    if [ "$deps_got" != "$deps_want" ]; then
      rm -rf "$deps_tmp"
      echo "$deps_name has SHA-256 $deps_got, not $deps_want. Stop." >&2
      exit 1
    fi
    case "$deps_name" in
      *.aar) unzip -q -o "$deps_tmp/$deps_name" classes.jar -d "$deps_tmp" ||
        { rm -rf "$deps_tmp"; echo "$deps_name has no classes.jar. Stop." >&2; exit 1; } ;;
      *) mv "$deps_tmp/$deps_name" "$deps_tmp/classes.jar" ;;
    esac
    rm -f "$deps_tmp/$deps_name"
    # ln -sn without -f fails when the link is there: the copy that another run put there first stays.
    ln -sn "$(basename "$deps_tmp")" "$deps_dir" 2>/dev/null || rm -rf "$deps_tmp"
    [ -f "$deps_dir/classes.jar" ] || { echo "$deps_name is not in $deps_dir. Stop." >&2; exit 1; }
  fi
  DEPS_JARS="${DEPS_JARS:+$DEPS_JARS:}$deps_dir/classes.jar"
done <<<"$DEPS_PINNED"
export DEPS_JARS
