#!/usr/bin/env bash
# Local build: inject the tweak (deb) + Pixie download manager into a decrypted
# Spotify IPA, producing both variants:
#   patched   -> deb + zxPluginsInject (LC-injected) + Pixie download manager
#   unpatched -> deb + Pixie download manager (no zxPluginsInject)
#
# Mirrors the relevant steps of .github/workflows/buildpatched.yml and
# buildnopatch.yml, plus the Pixie packaging from native-downloads.yml.
#
# Usage:
#   ./Scripts/build-injected-ipa.sh /path/to/Spotify-vanilla.ipa [patched|unpatched]
# Default variant: patched.
#
# Requires: THEOS, theos, cyan (pyzule-rw), ipapatch, dpkg, ldid, plutil,
#           ffmpeg not required here.

set -euo pipefail

VARIANT="${2:-patched}"
VANILLA_IPA="${1:-}"

[ -n "$VANILLA_IPA" ] && [ -f "$VANILLA_IPA" ] || {
    echo "usage: $0 <path/to/Spotify-vanilla.ipa> [patched|unpatched]" >&2
    exit 1
}

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

[ -n "${THEOS:-}" ] || { [ -d "$HOME/theos" ] && export THEOS="$HOME/theos" || { echo "THEOS not set"; exit 1; }; }

VERSION=$(grep -E '^Version:' control | awk '{print $2}')
SPOT_VERSION=$(unzip -p "$VANILLA_IPA" 'Payload/Spotify.app/Info.plist' \
    | plutil -extract CFBundleShortVersionString raw - 2>/dev/null || echo "unknown")
OUT_DIR="Outputs/IPAS"
mkdir -p "$OUT_DIR"

color() { printf '\033[1;32m==> %s\033[0m\n' "$*"; }

color "1/6  test gate"
./Scripts/run-tests.sh

color "2/6  build deb"
THEOS_PACKAGE_SCHEME=rootless make package FINALPACKAGE=1
DEB_FILE=$(ls -t packages/com.eevee.spotify_*.deb 2>/dev/null | head -1)
[ -n "$DEB_FILE" ] || { echo "deb not produced"; exit 1; }
DEB_EXTRACT="$REPO_DIR/Outputs/deb-extract"
rm -rf "$DEB_EXTRACT"; mkdir -p "$DEB_EXTRACT"
dpkg-deb -R "$DEB_FILE" "$DEB_EXTRACT"
DYLIB_SRC=$(find "$DEB_EXTRACT" -name 'EeveeSpotify.dylib' | head -1)
BUNDLE_SRC=$(find "$DEB_EXTRACT" -type d -name 'EeveeSpotify.bundle' | head -1)
FRAMEWORK_SRC=$(find "$DEB_EXTRACT" -type d -name 'EeveeSwiftProtobuf.framework' | head -1)
[ -n "$DYLIB_SRC" ] || { echo "dylib not in deb"; exit 1; }

add_pixie() {
    # $1 = IPA path (deb-injected). Adds the Pixie companion and verifies it.
    # Mirrors .github/workflows: targeted build when a target profile exists,
    # otherwise a code-shape (generic) build that needs no target profile.
    # (Non-restrictive: Pixie is injected for every Spotify version.)
    local target_profile="NativeDownloads/targets/spotify-$SPOT_VERSION.json"
    PIXIE_OUT="$(dirname "$1")/$(basename "$1").pixie.ipa"
    # The builder refuses to overwrite, and keeps a .relink-sources sidecar whose
    # mkdir is not idempotent, so clear both from an earlier run.
    rm -f "$PIXIE_OUT"
    rm -rf "${PIXIE_OUT%.ipa}.relink-sources"
    if [ -f "$target_profile" ]; then
        export PIXIE_TARGET="targets/spotify-$SPOT_VERSION.json"
        python3 NativeDownloads/tools/port/regenerate_headers.py
        python3 NativeDownloads/tools/validate_eevee_9192.py
        python3 NativeDownloads/tools/build_eevee_9192.py "$1" --eevee-dylib "$DYLIB_SRC" --output "$PIXIE_OUT" >/dev/null
    else
        echo "::notice::No target profile for Spotify $SPOT_VERSION; building Pixie from code shapes only."
        python3 NativeDownloads/tools/build_eevee_9192.py --generic "$1" --eevee-dylib "$DYLIB_SRC" --output "$PIXIE_OUT" >/dev/null
    fi
    mv -f "$PIXIE_OUT" "$1"
    unzip -l "$1" | grep 'SpotifyAudioProbe.dylib' >/dev/null || { echo "ERROR: SpotifyAudioProbe.dylib missing from $1"; exit 1; }
    if [ ! -f "$target_profile" ]; then
        LYRICS_IPA="$(dirname "$1")/$(basename "$1").lyrics.ipa"
        python3 NativeDownloads/tools/package_lyrics_viewer.py "$1" --output "$LYRICS_IPA"
        mv -f "$LYRICS_IPA" "$1"
    fi
}


strip_watch() {
    # $1 = IPA path. Remove Watch.app leftovers that break SideStore installs.
    local ipa="$1" dir base
    dir="$(dirname "$ipa")"
    base="$(basename "$ipa")"
    ( cd "$dir" && rm -rf Payload && unzip -q "$base" )
    if [ -d "$dir/Payload/Spotify.app/com.apple.WatchPlaceholder" ]; then
        rm -rf "$dir/Payload/Spotify.app/com.apple.WatchPlaceholder"
    fi
    if [ -d "$dir/Payload/Spotify.app/Watch" ]; then
        rm -rf "$dir/Payload/Spotify.app/Watch"
    fi
    rm -f "$dir/$base"
    ( cd "$dir" && zip -qry "$base" Payload )
    rm -rf "$dir/Payload"
}

apply_icons() {
    # $1 = IPA path. Stage custom app icons into the IPA.
    chmod +x Tools/alt-icons.sh
    Tools/alt-icons.sh "$1"
}

if [ "$VARIANT" = "patched" ]; then
    OUT="$OUT_DIR/EeveeSpotify-${VERSION}-${SPOT_VERSION}.ipa"
    color "3/6  cyan inject (deb -> IPA)"
    INJECT=("$DYLIB_SRC")
    [ -n "$FRAMEWORK_SRC" ] && INJECT+=("$FRAMEWORK_SRC")
    [ -n "$BUNDLE_SRC" ]    && INJECT+=("$BUNDLE_SRC")
    rm -f "$OUT"
    cyan -i "$VANILLA_IPA" -o "$OUT" -f "${INJECT[@]}" -c 9 -m 15.0 -du

    color "4/6  ipapatch LC-inject zxPluginsInject (patched)"
    chmod +x Tools/build-zxpi.sh
    Tools/build-zxpi.sh >/dev/null
    ipapatch --input "$OUT" --inplace --noconfirm --dylib packages/zxPluginsInject.dylib

    color "5/6  add Pixie download manager (patched)"
    add_pixie "$OUT"

    color "5b  strip Watch app (patched)"
    strip_watch "$OUT"

    color "5c  stage alternate app icons (patched)"
    apply_icons "$OUT"

    color "6/6  verify (patched)"
    # Read the listing into a variable: `unzip | grep -q` makes unzip die on SIGPIPE,
    # which pipefail reports as a failed pipeline.
    LISTING="$(unzip -l "$OUT")"
    grep -q 'SpotifyAudioProbe.dylib' <<<"$LISTING" || { echo "ERROR: SpotifyAudioProbe.dylib missing"; exit 1; }
    grep -q 'zxPluginsInject' <<<"$LISTING" || { echo "ERROR: patched IPA missing zxPluginsInject"; exit 1; }
    echo "OK: patched -> $OUT"
    ls -lh "$OUT"

elif [ "$VARIANT" = "unpatched" ]; then
    OUT="$OUT_DIR/EeveeSpotify-${VERSION}-${SPOT_VERSION}-unpatched.ipa"
    color "3/6  cyan inject (deb -> IPA, unpatched)"
    INJECT=("$DYLIB_SRC")
    [ -n "$FRAMEWORK_SRC" ] && INJECT+=("$FRAMEWORK_SRC")
    [ -n "$BUNDLE_SRC" ]    && INJECT+=("$BUNDLE_SRC")
    rm -f "$OUT"
    cyan -i "$VANILLA_IPA" -o "$OUT" -f "${INJECT[@]}" -c 9 -m 15.0 -du

    color "5/6  add Pixie download manager (unpatched)"
    add_pixie "$OUT"

    color "5b  strip Watch app (unpatched)"
    strip_watch "$OUT"

    color "5c  stage alternate app icons (unpatched)"
    apply_icons "$OUT"

    color "6/6  verify (unpatched)"
    LISTING="$(unzip -l "$OUT")"
    grep -q 'SpotifyAudioProbe.dylib' <<<"$LISTING" || { echo "ERROR: SpotifyAudioProbe.dylib missing"; exit 1; }
    if grep -q 'zxPluginsInject' <<<"$LISTING"; then
        echo "ERROR: unpatched IPA should NOT contain zxPluginsInject"; exit 1
    fi
    echo "OK: unpatched -> $OUT"
    ls -lh "$OUT"

else
    echo "unknown variant: $VARIANT (use patched or unpatched)" >&2
    exit 1
fi
