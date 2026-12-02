# The pinned Kotlin compiler. build.sh and test.sh source this file.
# It downloads the compiler once into KOTLIN_CACHE, checks its SHA-256, and sets KOTLINC and KOTLIN_STDLIB.
# Needs: curl, unzip, and sha256sum or shasum.
KOTLIN_VERSION=2.1.0
KOTLIN_SHA256=b6698d5728ad8f9edcdd01617d638073191d8a03139cc538a391b4e3759ad297

kotlin_dir="${KOTLIN_CACHE:-$HOME/.cache/brainhub-kotlin}/$KOTLIN_VERSION"
# A link whose folder is gone (a cleaned cache) would make every later ln -sn fail.
if [ -L "$kotlin_dir/kotlinc" ] && [ ! -e "$kotlin_dir/kotlinc" ]; then
  rm -f "$kotlin_dir/kotlinc"
fi
if [ ! -x "$kotlin_dir/kotlinc/bin/kotlinc" ]; then
  # Each run downloads into its own folder: two runs at the same time cannot spoil each other's files.
  mkdir -p "$kotlin_dir"
  kotlin_tmp="$(mktemp -d "$kotlin_dir/.tmp.XXXXXX")"
  kotlin_zip="$kotlin_tmp/kotlin-compiler.zip"
  curl -fsSL --retry 3 -o "$kotlin_zip" \
    "https://github.com/JetBrains/kotlin/releases/download/v$KOTLIN_VERSION/kotlin-compiler-$KOTLIN_VERSION.zip" ||
    { rm -rf "$kotlin_tmp"; echo "The Kotlin compiler download failed. Stop." >&2; exit 1; }
  if command -v sha256sum >/dev/null; then
    kotlin_got="$(sha256sum "$kotlin_zip" | cut -d' ' -f1)"
  else
    kotlin_got="$(shasum -a 256 "$kotlin_zip" | cut -d' ' -f1)"
  fi
  if [ "$kotlin_got" != "$KOTLIN_SHA256" ]; then
    rm -rf "$kotlin_tmp"
    echo "kotlin-compiler-$KOTLIN_VERSION.zip has SHA-256 $kotlin_got, not $KOTLIN_SHA256. Stop." >&2
    exit 1
  fi
  unzip -q "$kotlin_zip" -d "$kotlin_tmp" || { rm -rf "$kotlin_tmp"; echo "The Kotlin compiler zip does not unzip. Stop." >&2; exit 1; }
  rm -f "$kotlin_zip"
  # ln -sn without -f is one step and fails when the link is there: a compiler that another run put there first
  # stays, and this copy goes.
  ln -sn "$(basename "$kotlin_tmp")/kotlinc" "$kotlin_dir/kotlinc" 2>/dev/null || rm -rf "$kotlin_tmp"
  [ -x "$kotlin_dir/kotlinc/bin/kotlinc" ] || { echo "kotlinc is not in $kotlin_dir. Stop." >&2; exit 1; }
fi
export KOTLINC="$kotlin_dir/kotlinc/bin/kotlinc"
export KOTLIN_STDLIB="$kotlin_dir/kotlinc/lib/kotlin-stdlib.jar"
