# The pinned Kotlin compiler. build.sh and test.sh source this file.
# It downloads the compiler once into KOTLIN_CACHE, checks its SHA-256, and sets KOTLINC and KOTLIN_STDLIB.
# Needs: curl, unzip, and sha256sum or shasum.
KOTLIN_VERSION=2.1.0
KOTLIN_SHA256=b6698d5728ad8f9edcdd01617d638073191d8a03139cc538a391b4e3759ad297

kotlin_dir="${KOTLIN_CACHE:-$HOME/.cache/brainhub-kotlin}/$KOTLIN_VERSION"
if [ ! -x "$kotlin_dir/kotlinc/bin/kotlinc" ]; then
  mkdir -p "$kotlin_dir"
  kotlin_zip="$kotlin_dir/kotlin-compiler.zip.part"
  curl -fsSL --retry 3 -o "$kotlin_zip" \
    "https://github.com/JetBrains/kotlin/releases/download/v$KOTLIN_VERSION/kotlin-compiler-$KOTLIN_VERSION.zip"
  if command -v sha256sum >/dev/null; then
    kotlin_got="$(sha256sum "$kotlin_zip" | cut -d' ' -f1)"
  else
    kotlin_got="$(shasum -a 256 "$kotlin_zip" | cut -d' ' -f1)"
  fi
  if [ "$kotlin_got" != "$KOTLIN_SHA256" ]; then
    rm -f "$kotlin_zip"
    echo "kotlin-compiler-$KOTLIN_VERSION.zip has SHA-256 $kotlin_got, not $KOTLIN_SHA256. Stop." >&2
    exit 1
  fi
  # Unzip to a new folder, then move it: a stopped unzip leaves no half compiler.
  rm -rf "$kotlin_dir/unzip" "$kotlin_dir/kotlinc"
  unzip -q "$kotlin_zip" -d "$kotlin_dir/unzip"
  mv "$kotlin_dir/unzip/kotlinc" "$kotlin_dir/kotlinc"
  rm -rf "$kotlin_dir/unzip" "$kotlin_zip"
fi
export KOTLINC="$kotlin_dir/kotlinc/bin/kotlinc"
export KOTLIN_STDLIB="$kotlin_dir/kotlinc/lib/kotlin-stdlib.jar"
