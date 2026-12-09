#!/bin/bash
# Usage: scripts/release/release.sh <version> [--dry-run | --local] [--publish]
# One command per release: version bump, archive, Developer ID export, notarize + staple, DMG, Sparkle signature,
# and a new item (notes from CHANGELOG.md) at the top of the appcast (release/appcast.xml).
#   --dry-run  rehearsal: unsigned build, no Apple calls, no Sparkle key, the appcast item is only printed.
#   --publish  after a real release, create GitHub release v<version> on $REPO with the DMG, deltas and appcast.xml
#   --local    test build without Developer ID or notarization (unsigned, never for users); the rest is real.
# To try a version's update window and install on this Mac first, privately: scripts/release/update-test.sh <version>.
# Overrides for local update tests (defaults are the real release):
#   CONFIGURATION=Release  BUNDLE_ID=app.growmyfeed  SPARKLE_KEY_ACCOUNT=growmyfeed
#   SPARKLE_PUBLIC_KEY (else Config/Secrets.xcconfig)  FEED_URL=<GitHub latest-release appcast.xml>
#   DOWNLOAD_URL=<GitHub release v<version> assets>  APPCAST=release/appcast.xml  CHANGELOG=CHANGELOG.md
#   OUT_DIR=build/release.noindex/<version>  DERIVED_DATA=build/DerivedData.noindex  BUILD_NUMBER=<yyyymmddHHMM>
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"

VERSION=""; MODE=real; PUBLISH=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) MODE=dry ;;
    --local) MODE=local ;;
    --publish) PUBLISH=1 ;;
    *) VERSION="$arg" ;;
  esac
done
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: $0 <x.y.z> [--dry-run | --local] [--publish]" >&2; exit 2; }

# --- Hosting: GitHub Releases on the public repo ---
PROFILE="${NOTARY_PROFILE:-GrowMyFeed}"                                  # notarytool keychain profile name
REPO="${REPO:-ADudija/growmyfeed-app}"
FEED_URL="${FEED_URL:-https://github.com/$REPO/releases/latest/download/appcast.xml}"   # becomes SUFeedURL in the app
DOWNLOAD_URL="${DOWNLOAD_URL:-https://github.com/$REPO/releases/download/v$VERSION}"
# ------------------------------------------------------------------------------------
CONFIGURATION="${CONFIGURATION:-Release}"
BUNDLE_ID="${BUNDLE_ID:-app.growmyfeed}"
KEY_ACCOUNT="${SPARKLE_KEY_ACCOUNT:-growmyfeed}"
APPCAST="${APPCAST:-$ROOT/release/appcast.xml}"
CHANGELOG="${CHANGELOG:-$ROOT/CHANGELOG.md}"
OUT="${OUT_DIR:-$ROOT/build/release.noindex/$VERSION}"
DERIVED="${DERIVED_DATA:-$ROOT/build/DerivedData.noindex}"
BUILD="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
APP="$OUT/export/GrowMyFeed.app"
DMG="$OUT/GrowMyFeed-$VERSION.dmg"


step() { echo; echo "==> $*"; }
fail() { echo "FAILED: $*" >&2; exit 1; }
note() { echo "note: $*"; }
secret() { # read KEY from Config/Secrets.xcconfig without echoing it
  [ -f Config/Secrets.xcconfig ] || return 0
  grep -E "^$1[[:space:]]*=" Config/Secrets.xcconfig | tail -1 | sed -E 's/^[^=]*=[[:space:]]*//'
}

step "Preflight ($MODE)"
[[ "$FEED_URL" == https://* ]] || fail "update feed must be https"
TEAM="$(secret DEVELOPMENT_TEAM)"
PUBKEY="${SPARKLE_PUBLIC_KEY:-$(secret SPARKLE_PUBLIC_KEY)}"
command -v xcodegen >/dev/null || fail "xcodegen not installed (brew install xcodegen)"
if [ -z "$PUBKEY" ]; then
  [ $MODE = dry ] && note "SPARKLE_PUBLIC_KEY is empty: this build would not update itself" \
    || fail "SPARKLE_PUBLIC_KEY is empty in Config/Secrets.xcconfig (run Sparkle generate_keys once; the private key stays in the login Keychain)"
fi
# Release notes: the lines under "## <version>" in CHANGELOG.md, up to the next "## ".
NOTES="$(awk -v v="$VERSION" '/^## / { if (on) exit; on = ($2 == v); next } on' "$CHANGELOG" 2>/dev/null | sed '/^[[:space:]]*$/d' || true)"
if [ -z "$NOTES" ]; then
  [ $MODE = dry ] && note "no '## $VERSION' entry in $CHANGELOG" || fail "no '## $VERSION' entry in $CHANGELOG: write the release notes first"
fi
if [ $MODE != dry ] && grep -q "<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>" "$APPCAST" 2>/dev/null; then
  fail "$APPCAST already lists $VERSION"
fi
SIGNED=0
if [ $MODE = real ]; then
  IDENT="$(security find-identity -v -p codesigning | grep "Developer ID Application" | head -1 | awk -F'"' '{print $2}' || true)"
  [ -n "$TEAM" ] || fail "DEVELOPMENT_TEAM is empty in Config/Secrets.xcconfig"
  [ -n "$IDENT" ] || fail "no Developer ID Application certificate in the keychain. Create one (Xcode > Settings > Accounts > Manage Certificates), or run with --local for an unsigned test build"
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
    || fail "no notarytool profile '$PROFILE'. Run: xcrun notarytool store-credentials $PROFILE --apple-id <id> --team-id $TEAM"
  SIGNED=1
else
  note "no Developer ID signing and no notarization in a $MODE run: the app is unsigned (test only; Gatekeeper blocks it on other Macs)"
fi
rm -rf "$OUT"; mkdir -p "$OUT"

step "Version $VERSION ($BUILD)"
if [ $MODE = real ]; then
  sed -i '' -E "s/^( *MARKETING_VERSION:) .*/\\1 \"$VERSION\"/; s/^( *CURRENT_PROJECT_VERSION:) .*/\\1 \"$BUILD\"/" project.yml
  grep -q "MARKETING_VERSION: \"$VERSION\"" project.yml || fail "project.yml MARKETING_VERSION is not $VERSION"
else
  note "project.yml is left alone; the version goes to xcodebuild only"
fi
xcodegen generate >/dev/null || fail "xcodegen failed"

step "Archive ($CONFIGURATION)"
SETTINGS=(MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD"
          SPARKLE_PUBLIC_KEY="$PUBKEY" SPARKLE_FEED_URL="$FEED_URL")
[ "$BUNDLE_ID" = app.growmyfeed ] || SETTINGS+=(PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID")
if [ $SIGNED = 1 ]; then SETTINGS+=(CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$TEAM"); else SETTINGS+=(CODE_SIGNING_ALLOWED=NO); fi
if ! xcodebuild archive -project GrowMyFeed.xcodeproj -scheme GrowMyFeed -configuration "$CONFIGURATION" \
     -derivedDataPath "$DERIVED" -archivePath "$OUT/GrowMyFeed.xcarchive" -allowProvisioningUpdates "${SETTINGS[@]}" > "$OUT/archive.log" 2>&1; then
  grep -E "error:" "$OUT/archive.log" | sort -u | head -10 || tail -15 "$OUT/archive.log"
  fail "archive failed, see $OUT/archive.log"
fi

step "Check built version and update keys"
BUILT="$OUT/GrowMyFeed.xcarchive/Products/Applications/GrowMyFeed.app"
for plist in "$BUILT/Contents/Info.plist"; do
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" = "$VERSION" ] || fail "CFBundleShortVersionString is not $VERSION in $plist"
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")" = "$BUILD" ] || fail "CFBundleVersion is not $BUILD in $plist"
done
INFO="$BUILT/Contents/Info.plist"
[ "$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$INFO")" = "$FEED_URL" ] || fail "SUFeedURL in the app is not $FEED_URL"
[ "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$INFO")" = "$PUBKEY" ] || fail "SUPublicEDKey in the app is not the configured key"
echo "app reports $VERSION ($BUILD); feed $FEED_URL"

step "Export"
if [ $SIGNED = 1 ]; then
  cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>destination</key><string>export</string>
</dict></plist>
PLIST
  xcodebuild -exportArchive -archivePath "$OUT/GrowMyFeed.xcarchive" -exportPath "$OUT/export" \
    -exportOptionsPlist "$OUT/ExportOptions.plist" -allowProvisioningUpdates > "$OUT/export.log" 2>&1 || { tail -15 "$OUT/export.log"; fail "export failed"; }
  codesign --verify --deep --strict "$APP" || fail "the exported app does not verify"
else
  mkdir -p "$OUT/export"; ditto "$BUILT" "$APP"
  note "unsigned app copied from the archive"
fi

notarize() { # submit $1, staple $2; real releases only
  if [ $MODE = real ]; then
    # A dropped connection while waiting is not a rejection: submit again a few times before giving up.
    local attempt
    for attempt in 1 2 3; do
        xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait && break
        [ "$attempt" = 3 ] && fail "notarization failed for $1"
        sleep 30
    done
    # Apple's ticket service drops connections now and then: try a few times before giving up.
    local try
    for try in 1 2 3 4 5; do
        xcrun stapler staple "$2" && xcrun stapler validate "$2" && break
        [ "$try" = 5 ] && fail "stapling failed for $2"
        sleep 30
    done
  else
    echo "[$MODE] skipped: notarize $(basename "$1")"
  fi
}

step "Notarize app"
ZIP="$OUT/GrowMyFeed-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
notarize "$ZIP" "$APP"
if [ $MODE = real ]; then spctl --assess --type execute "$APP" || fail "Gatekeeper rejects the notarized app"; fi

step "Build DMG"
STAGE="$OUT/dmg"; rm -rf "$STAGE"; mkdir -p "$STAGE"
ditto "$APP" "$STAGE/GrowMyFeed.app"; ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "GrowMyFeed" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null || fail "hdiutil failed"
if [ $SIGNED = 1 ]; then codesign --force --timestamp --sign "$IDENT" "$DMG"; fi

step "Notarize DMG"
notarize "$DMG" "$DMG"

step "Sparkle signature"
SIGN_UPDATE="${SIGN_UPDATE:-$DERIVED/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update}"
SIZE="$(stat -f%z "$DMG")"
if [ $MODE = dry ]; then
  SIG="DRY_RUN_SIGNATURE"; echo "[dry-run] skipped: sign_update"
else
  [ -x "$SIGN_UPDATE" ] || fail "sign_update not found at $SIGN_UPDATE"
  SIG="$("$SIGN_UPDATE" --account "$KEY_ACCOUNT" -p "$DMG")" || fail "sign_update failed (is the private key for '$KEY_ACCOUNT' in the login Keychain?)"
  [ -n "$SIG" ] || fail "sign_update gave no signature"
  "$SIGN_UPDATE" --account "$KEY_ACCOUNT" --verify "$DMG" "$SIG" >/dev/null 2>&1 || fail "the signature does not verify with the Keychain key"
fi

step "Update patches"
DELTAS=""
if [ $MODE = dry ]; then
  echo "[dry-run] skipped: patches"
else
  [ -f "$APPCAST" ] && SPARKLE_KEY_ACCOUNT="$KEY_ACCOUNT" DOWNLOAD_URL="$DOWNLOAD_URL" \
    "$ROOT/scripts/release/deltas.sh" "$APP" "$VERSION" "$OUT" "$APPCAST" "$(dirname "$SIGN_UPDATE")"
  [ -s "$OUT/deltas.xml" ] && DELTAS="$(printf '      <sparkle:deltas>\n%s\n      </sparkle:deltas>' "$(cat "$OUT/deltas.xml")")"
fi

step "Appcast"
ITEM="$OUT/item.xml"
LIST="$(printf '%s\n' "$NOTES" | sed -E 's/^[-*][[:space:]]*//; s/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s#^(.+)$#<li>\1</li>#' | tr -d '\n')"
cat > "$ITEM" <<XML
    <item>
      <title>Version $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.4</sparkle:minimumSystemVersion>
      <description><![CDATA[<ul>$LIST</ul>]]></description>
      <enclosure url="$DOWNLOAD_URL/GrowMyFeed-$VERSION.dmg" length="$SIZE" type="application/octet-stream" sparkle:edSignature="$SIG"/>
$DELTAS
    </item>
XML
if [ $MODE = dry ]; then
  echo "[dry-run] appcast item that would be added:"; cat "$ITEM"
else
  mkdir -p "$(dirname "$APPCAST")"
  [ -f "$APPCAST" ] || cat > "$APPCAST" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>GrowMyFeed</title>
    <link>$FEED_URL</link>
    <description>GrowMyFeed updates</description>
  </channel>
</rss>
XML
  # Newest first: before the first <item>, or before </channel> in an empty feed.
  python3 -I - "$APPCAST" "$ITEM" <<'PY'
import sys
feed, item = open(sys.argv[1]).read(), open(sys.argv[2]).read()
at = feed.find("    <item>")
at = feed.find("  </channel>") if at < 0 else at
open(sys.argv[1], "w").write(feed[:at] + item + feed[at:])
PY
  xmllint --noout "$APPCAST" || fail "appcast is not valid XML"
  echo "appcast updated: $APPCAST"
fi

if [ $PUBLISH = 1 ]; then
  [ $MODE = real ] || fail "--publish only works with a real release (not --local or --dry-run)"
  step "Publish to GitHub Releases ($REPO)"
  assets=("$DMG" "$APPCAST")
  for delta in "$OUT"/*.delta; do [ -f "$delta" ] && assets+=("$delta"); done
  cp "$DMG" "$OUT/GrowMyFeed.dmg"; assets+=("$OUT/GrowMyFeed.dmg")
  notes="$NOTES"
  gh release create "v$VERSION" "${assets[@]}" --repo "$REPO" --title "GrowMyFeed $VERSION" --notes "$notes" --latest \
    || fail "GitHub release failed"
  echo "published $VERSION to https://github.com/$REPO/releases/tag/v$VERSION"
fi

step "Done: $DMG"
case $MODE in
  real) [ $PUBLISH = 1 ] && echo "Published; $DOWNLOAD_URL/GrowMyFeed-$VERSION.dmg and $FEED_URL are live." \
          || echo "Next: rerun the upload with --publish . " ;;
  local) echo "Local test build: unsigned, not notarized. Never upload it." ;;
  dry) echo "Dry run finished; project.yml and the appcast are unchanged." ;;
esac
