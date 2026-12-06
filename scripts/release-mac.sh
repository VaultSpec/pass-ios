#!/bin/bash
# Archives, signs, notarizes and packages VaultSpec Pass for Mac as a DMG.
#
#   scripts/release-mac.sh             the whole release
#   scripts/release-mac.sh --dry-run   builds an unsigned DMG, to check the steps. Not for distribution.
#
# A release needs a Developer ID Application certificate and notary credentials saved once with
#   xcrun notarytool store-credentials vaultspec-notary
# (or another name, in NOTARY_PROFILE). Nothing is uploaded except to Apple's notary service.
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM=K5KR26N33M
PROFILE="${NOTARY_PROFILE:-vaultspec-notary}"
OUT="${OUT:-build/release}"
DRY=0
case "${1:-}" in
  "") ;;
  --dry-run) DRY=1 ;;
  *) sed -n '2,9p' "$0"; exit 2 ;;
esac
fail() { echo "error: $1" >&2; exit 1; }

if [ "$DRY" = 0 ]; then
  [ -z "$(git status --porcelain)" ] || fail "Commit your changes first: a release must match a commit."
  security find-identity -v -p codesigning | grep -q "Developer ID Application.*($TEAM)" || fail "No Developer ID Application certificate for team $TEAM."
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 || fail "No notary credentials called $PROFILE. Run: xcrun notarytool store-credentials $PROFILE"
fi

mkdir -p "$OUT"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vaultspec-release.XXXXXX")"
trap 'rm -rf "${WORK:?}"' EXIT

ARCHIVE="$WORK/Pass.xcarchive"
ARGS=(archive -project VaultSpecPass.xcodeproj -scheme VaultSpecPassMac -configuration Release
      -destination "generic/platform=macOS" -archivePath "$ARCHIVE" -derivedDataPath "$WORK/dd" -quiet)
if [ "$DRY" = 1 ]; then
  xcodebuild "${ARGS[@]}" CODE_SIGNING_ALLOWED=NO
  APP="$ARCHIVE/Products/Applications/VaultSpec Pass.app"
else
  xcodebuild "${ARGS[@]}" -allowProvisioningUpdates
  cat > "$WORK/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>teamID</key><string>$TEAM</string>
<key>signingStyle</key><string>automatic</string>
</dict></plist>
PLIST
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$WORK/export" -exportOptionsPlist "$WORK/export.plist" -allowProvisioningUpdates -quiet
  APP="$WORK/export/VaultSpec Pass.app"
fi

[ -x "$APP/Contents/MacOS/vsp" ] || fail "vsp is missing from the app."
[ -d "$APP/Contents/PlugIns/VaultSpecPassAutoFillMac.appex" ] || fail "The AutoFill extension is missing from the app."
# Debug-only switches must never ship.
for file in "$APP/Contents/MacOS/VaultSpec Pass" "$APP/Contents/MacOS/vsp"; do
  # grep -c reads to the end: with -q, strings can die of SIGPIPE and pipefail would hide the match.
  [ "$(strings -a "$file" | grep -c -- -approveDemoAgents || true)" = 0 ] || fail "$file contains a debug switch."
done
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APP/Contents/Info.plist")"
NAME="VaultSpec-Pass-$VERSION-$BUILD"
[ "$DRY" = 1 ] && NAME="$NAME-unsigned"

notarize() {
  local result
  result="$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json)"
  [ "$(printf %s "$result" | plutil -extract status raw -o - -- -)" = Accepted ] || fail "Apple didn't accept $1: $result"
}

if [ "$DRY" = 0 ]; then
  codesign --verify --deep --strict --verbose=2 "$APP"
  for part in "$APP" "$APP/Contents/MacOS/vsp" "$APP/Contents/PlugIns/VaultSpecPassAutoFillMac.appex"; do
    ENT="$(codesign -d --entitlements - --xml "$part" 2>/dev/null || true)"
    case "$ENT" in *get-task-allow*) fail "$part can be debugged." ;; esac
    FLAGS="$(codesign -dv "$part" 2>&1)"
    case "$FLAGS" in *runtime*) ;; *) fail "$part has no hardened runtime." ;; esac
  done
  ditto -c -k --keepParent "$APP" "$WORK/app.zip"
  notarize "$WORK/app.zip"
  xcrun stapler staple "$APP"
fi

# The DMG window: a background picture (scripts/dmg/background.tiff, from render-background.swift) with the app and
# Applications placed on it. dmgbuild writes Finder's layout without scripting Finder; it's installed once, pinned.
DMGBUILD="build/dmgbuild-venv"
if [ ! -x "$DMGBUILD/bin/dmgbuild" ]; then
  python3 -m venv "$DMGBUILD"
  "$DMGBUILD/bin/pip" install --quiet "dmgbuild==2.0.0"
fi
"$DMGBUILD/bin/dmgbuild" -s scripts/dmg/dmg-settings.py -D app="$APP" -D background="$PWD/scripts/dmg/background.tiff" \
  "VaultSpec Pass" "$WORK/rw.sparsebundle" >/dev/null
hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$WORK/mnt" "$WORK/rw.sparsebundle"
"$DMGBUILD/bin/python" -I scripts/dmg/finder-view.py "$WORK/mnt/.DS_Store"
hdiutil detach -quiet "$WORK/mnt"
rm -f "$OUT/$NAME.dmg"
hdiutil convert -quiet "$WORK/rw.sparsebundle" -format UDZO -imagekey zlib-level=9 -o "$OUT/$NAME.dmg"

if [ "$DRY" = 0 ]; then
  codesign --sign "Developer ID Application" --timestamp "$OUT/$NAME.dmg"
  notarize "$OUT/$NAME.dmg"
  xcrun stapler staple "$OUT/$NAME.dmg"
  spctl --assess --type open --context context:primary-signature --verbose "$OUT/$NAME.dmg"
fi
(cd "$OUT" && shasum -a 256 "$NAME.dmg" | tee "$NAME.dmg.sha256")
echo "$OUT/$NAME.dmg"
