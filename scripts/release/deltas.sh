#!/bin/bash
# Usage: scripts/release/deltas.sh <new .app> <version> <out dir> <appcast> <Sparkle bin dir>
# Makes small Sparkle patches from the last few published versions to <new .app>, and writes <out dir>/deltas.xml.
# A patch that can't be made or doesn't check out is left out: that version simply gets the full download.
# Env: SPARKLE_KEY_ACCOUNT (default ed25519), DOWNLOAD_URL, DELTA_COUNT (default 3).
set -uo pipefail
NEW_APP="$1"; VERSION="$2"; OUT="$3"; APPCAST="$4"; BIN="$5"
KEY_ACCOUNT="${SPARKLE_KEY_ACCOUNT:-ed25519}"
DOWNLOAD_URL="${DOWNLOAD_URL:-https://growmyfeed.app/downloads}"
COUNT="${DELTA_COUNT:-3}"
WORK="$OUT/delta-work"
XML="$OUT/deltas.xml"
note() { echo "note: $*"; }

mkdir -p "$OUT"; : > "$XML"

# A copy of an app stays in LaunchServices until it is unregistered, and shows up in Spotlight and Settings.
drop_app() { [ -d "$1" ] || return 0; /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$1" 2>/dev/null; rm -rf "$1"; }

one_delta() { # build short url signature
  local build="$1" short="$2" url="$3" sig="$4"
  local dir="$WORK/$build" name="GrowMyFeed-$VERSION-from-$build.delta"
  mkdir -p "$dir"
  curl -fsSL --retry 3 -o "$dir/old.dmg" "$url" || { note "$short: download failed"; return 1; }
  # Only a patch from the genuine old release is any use.
  "$BIN/sign_update" --account "$KEY_ACCOUNT" --verify "$dir/old.dmg" "$sig" >/dev/null 2>&1 || { note "$short: the published installer doesn't match its signature"; return 1; }
  hdiutil attach "$dir/old.dmg" -readonly -nobrowse -mountpoint "$dir/mnt" >/dev/null || { note "$short: couldn't open the installer"; return 1; }
  mkdir -p "$dir/applied"
  ditto "$dir/mnt/GrowMyFeed.app" "$dir/old/GrowMyFeed.app"
  hdiutil detach "$dir/mnt" -force >/dev/null
  local ok=1
  if "$BIN/BinaryDelta" create "$dir/old/GrowMyFeed.app" "$NEW_APP" "$OUT/$name" \
    && "$BIN/BinaryDelta" apply "$dir/old/GrowMyFeed.app" "$dir/applied/GrowMyFeed.app" "$OUT/$name" \
    && diff -r "$NEW_APP" "$dir/applied/GrowMyFeed.app" >/dev/null; then
    # An unsigned --local test build has nothing to verify.
    if codesign -dv "$NEW_APP" >/dev/null 2>&1; then
      codesign --verify --deep --strict "$dir/applied/GrowMyFeed.app" || ok=0
    fi
  else
    ok=0
  fi
  drop_app "$dir/old/GrowMyFeed.app"; drop_app "$dir/applied/GrowMyFeed.app"
  if [ $ok = 0 ]; then note "$short: the patch didn't rebuild the new app exactly"; rm -f "$OUT/$name"; return 1; fi
  local dsig size
  dsig="$("$BIN/sign_update" --account "$KEY_ACCOUNT" -p "$OUT/$name")" || { note "$short: couldn't sign the patch"; rm -f "$OUT/$name"; return 1; }
  [ -n "$dsig" ] || { note "$short: couldn't sign the patch"; rm -f "$OUT/$name"; return 1; }
  size="$(stat -f%z "$OUT/$name")"
  echo "        <enclosure url=\"$DOWNLOAD_URL/$name\" sparkle:deltaFrom=\"$build\" length=\"$size\" type=\"application/octet-stream\" sparkle:edSignature=\"$dsig\"/>" >> "$XML"
  echo "$short -> $VERSION: $((size / 1024)) KB"
}

while IFS=$'\t' read -r build short url sig; do
  [ -n "$build" ] || continue
  one_delta "$build" "$short" "$url" "$sig" || note "$short gets the full download"
  hdiutil detach "$WORK/$build/mnt" -force >/dev/null 2>&1
done < <(python3 -I - "$APPCAST" "$VERSION" "$COUNT" <<'PY'
import sys, xml.etree.ElementTree as ET
S = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
items = [i for i in ET.parse(sys.argv[1]).getroot().iter("item") if i.findtext(S + "shortVersionString") != sys.argv[2]]
for i in items[:int(sys.argv[3])]:
    e = i.find("enclosure")
    print("\t".join([i.findtext(S + "version"), i.findtext(S + "shortVersionString"), e.get("url"), e.get(S + "edSignature")]))
PY
)
rm -rf "$WORK"
exit 0
