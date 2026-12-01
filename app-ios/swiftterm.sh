#!/usr/bin/env bash
# Builds SwiftTerm (MIT, https://github.com/migueldeicaza/SwiftTerm) as a static library for the iPhone app, from
# the commit in swiftterm.commit (tag v1.20.0). It needs git and Xcode. build.sh runs it.
# Usage: app-ios/swiftterm.sh SDK-NAME TARGET-TRIPLE. The module and library go to app-ios/Vendor/SwiftTerm/<triple>.
set -euo pipefail
cd "$(dirname "$0")"
commit="$(cat swiftterm.commit)"
sdkname="$1" triple="$2"
src="Vendor/SwiftTerm/src"
out="Vendor/SwiftTerm/$triple"
if [ "$(git -C "$src" rev-parse HEAD 2>/dev/null)" != "$commit" ]; then
  rm -rf "$src"
  mkdir -p "$src"
  git -C "$src" init -q
  git -C "$src" fetch -q --depth 1 https://github.com/migueldeicaza/SwiftTerm.git "$commit"
  git -C "$src" checkout -q FETCH_HEAD
fi
[ -f "$out/libSwiftTerm.a" ] && [ "$(cat "$out/commit" 2>/dev/null)" = "$commit" ] && exit 0
rm -rf "$out"
mkdir -p "$out"
# SwiftPM writes this file with a build plugin. Without SwiftPM, it is written here.
cat >"$out/BuildInfo.swift" <<SWIFT
public enum SwiftTermBuildInfo {
    public static let branch: String? = nil
    public static let tag: String? = "v1.20.0"
    public static let commit: String? = "$commit"
    public static let hasUncommittedChanges: Bool? = false
    public static let version: String = "v1.20.0"
}
SWIFT
sources=()
while IFS= read -r file; do sources+=("$file"); done < <(find "$src/Sources/SwiftTerm" -name '*.swift' -not -path '*/Mac/*' | sort)
xcrun --sdk "$sdkname" swiftc -sdk "$(xcrun --sdk "$sdkname" --show-sdk-path)" -target "$triple" -O -wmo \
  -parse-as-library -swift-version 5 -module-name SwiftTerm -emit-library -static -emit-module \
  -emit-module-path "$out/SwiftTerm.swiftmodule" -o "$out/libSwiftTerm.a" "${sources[@]}" "$out/BuildInfo.swift"
cp "$src/LICENSE" "$out/LICENSE"
echo "$commit" >"$out/commit"
