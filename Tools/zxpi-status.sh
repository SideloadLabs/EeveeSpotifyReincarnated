#!/usr/bin/env bash

# Report whether zxPluginsInject is already loaded by every app executable in an IPA.
# Exit 0: unpatched; 10: fully patched; 11: partially patched; 2: invalid/unreadable.

set -euo pipefail

IPA="${1:-}"
if [[ -z "$IPA" || ! -f "$IPA" ]]; then
  echo "Usage: $0 /path/to/app.ipa" >&2
  exit 2
fi
IPA="$(cd "$(dirname "$IPA")" && pwd)/$(basename "$IPA")"

UNZIP_BIN="${UNZIP_BIN:-unzip}"
PLUTIL_BIN="${PLUTIL_BIN:-plutil}"
OTOOL_BIN="${OTOOL_BIN:-otool}"

STAGING="$(mktemp -d "${TMPDIR:-/tmp}/zxpi-status.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT

if ! (cd "$STAGING" && "$UNZIP_BIN" -q "$IPA"); then
  echo "Unable to unzip IPA: $IPA" >&2
  exit 2
fi

TARGET_COUNT=0
PATCHED_COUNT=0
PARTIAL_NAMES=""

while IFS= read -r -d '' plist; do
  case "$plist" in
    */Watch/Info.plist|*/WatchKit/Info.plist|*/com.apple.WatchPlaceholder/Info.plist)
      continue
      ;;
  esac
  case "$plist" in
    */*.app/Info.plist|*/*.appex/Info.plist)
      ;;
    *)
      continue
      ;;
  esac

  executable="$("$PLUTIL_BIN" -extract CFBundleExecutable raw -o - "$plist" 2>/dev/null || true)"
  if [[ -z "$executable" ]]; then
    continue
  fi

  executable_path="$(dirname "$plist")/$executable"
  if [[ ! -f "$executable_path" ]]; then
    continue
  fi

  TARGET_COUNT=$((TARGET_COUNT + 1))
  if "$OTOOL_BIN" -L "$executable_path" 2>/dev/null | grep -F -q '@rpath/zxPluginsInject.dylib'; then
    PATCHED_COUNT=$((PATCHED_COUNT + 1))
  else
    plist_dir="$(dirname "$plist")"
    plist_name="$(basename "$plist_dir")"
    PARTIAL_NAMES="${PARTIAL_NAMES}${PARTIAL_NAMES:+, }${plist_name}"
  fi
done < <(find "$STAGING/Payload" -type f -name Info.plist -print0 2>/dev/null)

if [[ "$TARGET_COUNT" -eq 0 ]]; then
  echo "Unable to find app or extension executables in IPA" >&2
  exit 2
fi

if [[ "$PATCHED_COUNT" -eq "$TARGET_COUNT" ]]; then
  echo "zxPluginsInject is already loaded by all $TARGET_COUNT app executables"
  exit 10
fi

if [[ "$PATCHED_COUNT" -gt 0 ]]; then
  echo "zxPluginsInject is only present in $PATCHED_COUNT of $TARGET_COUNT app executables (missing: $PARTIAL_NAMES)" >&2
  exit 11
fi

echo "zxPluginsInject is not loaded by any of $TARGET_COUNT app executables"
exit 0
