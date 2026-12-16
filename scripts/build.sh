#!/bin/bash
# Usage: scripts/build.sh /absolute/new/path/STRÖM.app
# Needs: LIBTORRENT_INCLUDE, LIBTORRENT_LIB (dir with libtorrent-rasterbar.2.0.15.dylib), OPENSSL_LIB.
# Never overwrites an existing target. Signs ad-hoc (local testing only).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
target="${1:?absolute .app path}"
case "$target" in /*.app) ;; *) echo 'Expected an absolute .app path' >&2; exit 2;; esac
[ -e "$target" ] && { echo 'Target exists; refusing to overwrite.' >&2; exit 3; }
# Defaults: the vendored copy (private repository). The public repository has none, so set both variables there.
[ -n "${LIBTORRENT_INCLUDE:-}" ] || { [ -d "$root/vendor/libtorrent/include" ] && LIBTORRENT_INCLUDE="$root/vendor/libtorrent/include"; }
[ -n "${LIBTORRENT_LIB:-}" ] || { [ -d "$root/vendor/libtorrent/lib" ] && LIBTORRENT_LIB="$root/vendor/libtorrent/lib"; }
: "${LIBTORRENT_INCLUDE:?set LIBTORRENT_INCLUDE (libtorrent 2.0.15 headers)}" "${LIBTORRENT_LIB:?set LIBTORRENT_LIB (folder with libtorrent-rasterbar.2.0.15.dylib)}"
OPENSSL_LIB="${OPENSSL_LIB:-/opt/homebrew/opt/openssl@3/lib}"
b="$(mktemp -d "${TMPDIR:-/tmp}/strom-build.XXXXXX")"; app="$b/STRÖM.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Licenses" "$app/Contents/Frameworks"
swift_files=("$root"/src/*.swift)
main_files=(); for f in "${swift_files[@]}"; do [ "$(basename "$f")" = StromSleepWatchdog.swift ] || main_files+=("$f"); done
c++ -std=c++17 -c -I"$LIBTORRENT_INCLUDE" -I/opt/homebrew/include "$root/src/strom-engine.cpp" -o "$b/engine.o"
# STROM_SWIFT_FLAGS is for the sandbox QA build only (e.g. -DSTROM_LICENSE_TESTING). By default the video player integration is on.
swiftc ${STROM_SWIFT_FLAGS--DSTROM_VIDEO_PREVIEW} -parse-as-library "${main_files[@]}" "$b/engine.o" -L"$LIBTORRENT_LIB" -ltorrent-rasterbar -lc++ \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o "$app/Contents/MacOS/Strom"
swiftc "$root/src/StromSleepWatchdog.swift" -o "$app/Contents/MacOS/StromSleepWatchdog"
cp "$root/resources/Info.plist" "$app/Contents/Info.plist"
cp "$root/resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
cp "$root/resources/StromLogo.png" "$app/Contents/Resources/StromLogo.png"
cp "$root/resources/StromLogoDark.png" "$app/Contents/Resources/StromLogoDark.png"
cp "$root/resources/AppIconMain.png" "$root/resources/AppIconDark.png" "$root/resources/AppIconLight.png" "$app/Contents/Resources/"
[ -f "$root/resources/GitHubMark.png" ] && cp "$root/resources/GitHubMark.png" "$app/Contents/Resources/GitHubMark.png"
[ -f "$root/resources/PlayerIcon.png" ] && cp "$root/resources/PlayerIcon.png" "$app/Contents/Resources/PlayerIcon.png"
[ -f "$root/resources/PlayerGlyph.png" ] && cp "$root/resources/PlayerGlyph.png" "$app/Contents/Resources/PlayerGlyph.png"
[ -d "$root/resources/Licenses" ] && cp "$root"/resources/Licenses/* "$app/Contents/Resources/Licenses/"
cp "$LIBTORRENT_LIB/libtorrent-rasterbar.2.0.15.dylib" "$app/Contents/Frameworks/libtorrent-rasterbar.2.0.dylib"
cp -L "$OPENSSL_LIB/libssl.3.dylib" "$OPENSSL_LIB/libcrypto.3.dylib" "$app/Contents/Frameworks/"
chmod u+w "$app/Contents/Frameworks/"*.dylib
# Homebrew can link either through opt/ or directly to a versioned Cellar path.
# Resolve both spellings to the shipped libraries before Developer ID library validation.
for f in "$app"/Contents/Frameworks/*.dylib; do
  while IFS= read -r dependency; do
    case "$dependency" in
      /*/libssl.3.dylib|/*/libcrypto.3.dylib)
        install_name_tool -change "$dependency" "@loader_path/$(basename "$dependency")" "$f" ;;
    esac
  done < <(otool -L "$f" | tail -n +2 | awk '{print $1}')
done
xattr -cr "$app"; codesign --force --deep --sign - "$app"; codesign --verify --deep --strict "$app"
ditto --noextattr "$app" "$target"; echo "Built: $target"
