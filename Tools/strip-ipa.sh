#!/usr/bin/env bash
# Strip Watch components and optionally native .appex from Spotify.ipa.
# Modifies in place.
#
# Usage: Tools/strip-ipa.sh [--watch-only] path/to/Eevee.ipa

set -euo pipefail

MODE=all
if [ "${1:-}" = "--watch-only" ]; then
    MODE=watch
    shift
fi

IPA="${1:-}"
[ -f "$IPA" ] || { echo "usage: $0 [--watch-only] path/to/Eevee.ipa" >&2; exit 1; }

IPA_ABS=$(cd "$(dirname "$IPA")" && pwd)/$(basename "$IPA")
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
command -v python3 >/dev/null 2>&1 || {
    echo "python3 is required to verify stripped IPA plist files" >&2
    exit 1
}

( cd "$WORK" && unzip -q "$IPA_ABS" )

APP=$(find "$WORK/Payload" -maxdepth 2 -name '*.app' -type d | head -1)
[ -n "$APP" ] || { echo "no .app under Payload/" >&2; exit 1; }

rm -rf \
    "$APP/Watch" \
    "$APP/WatchKit" \
    "$APP/WatchKitSupport" \
    "$APP/com.apple.WatchPlaceholder" \
    "$WORK/Payload/WatchKitSupport"

if [ "$MODE" = all ]; then
    rm -rf "$APP/PlugIns" "$APP/Extensions"
    find "$APP" -name '*.appex' -type d -prune -exec rm -rf {} +
fi

# Check plist metadata too, so an unexpected Watch bundle path cannot slip through.
python3 - "$APP" <<'PY'
import os
import plistlib
import sys

app = sys.argv[1]
leftover = []
for root, dirs, files in os.walk(app):
    if "_CodeSignature" in dirs:
        dirs.remove("_CodeSignature")
    if "Info.plist" not in files:
        continue
    path = os.path.join(root, "Info.plist")
    try:
        with open(path, "rb") as handle:
            info = plistlib.load(handle)
    except (OSError, plistlib.InvalidFileException):
        continue
    bundle_id = str(info.get("CFBundleIdentifier", "")).lower()
    companion_id = info.get("WKCompanionAppBundleIdentifier")
    if "watchkitapp" in bundle_id or companion_id is not None:
        leftover.append(
            f"{os.path.relpath(path, app)} -> "
            f"CFBundleIdentifier={bundle_id or '<missing>'}, "
            f"WKCompanionAppBundleIdentifier={companion_id or '<missing>'}"
        )
if leftover:
    print("Watch component survived strip:", file=sys.stderr)
    print("\n".join(leftover), file=sys.stderr)
    sys.exit(1)
PY

# zip -u doesn't reliably drop removed entries — rebuild fresh.
rm -f "$IPA_ABS"
( cd "$WORK" && zip -qry "$IPA_ABS" Payload )

echo "stripped: $IPA_ABS"
