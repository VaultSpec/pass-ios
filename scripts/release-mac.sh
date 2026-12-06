#!/bin/bash
# Archives, signs, notarizes and packages VaultSpec Pass for Mac as a DMG.
#
#   scripts/release-mac.sh             the whole release, left in build/release for you to publish
#   scripts/release-mac.sh --dry-run   builds an unsigned DMG, to check the steps. Not for distribution.
#   scripts/release-mac.sh --publish NOTES.md --headline "What's new, in a few words"
#                                      the whole release, then publishes it: the GitHub release v<version> with
#                                      NOTES.md (Markdown bullets) as its notes and the DMG as VaultSpec-Pass-mac.dmg,
#                                      then the update feed and the Pass page's announcement, committed and pushed
#                                      in pass-FE. Asks before uploading anything.
#
# A release needs a Developer ID Application certificate and notary credentials saved once with
#   xcrun notarytool store-credentials vaultspec-notary
# (or another name, in NOTARY_PROFILE), and the Sparkle update key in the login Keychain (account
# "vaultspec-pass", made once with Sparkle's generate_keys). It signs the DMG for Sparkle and adds it to the update
# feed in pass-FE (APPCAST, default ../web/public/pass/appcast.xml), signing the feed too. Without --publish nothing is
# uploaded except to Apple's notary service: publish the GitHub release first, then push the feed.
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM=K5KR26N33M
PROFILE="${NOTARY_PROFILE:-vaultspec-notary}"
SPARKLE_ACCOUNT=vaultspec-pass
APPCAST="${APPCAST:-../web/public/pass/appcast.xml}"
OUT="${OUT:-build/release}"
REPO=VaultSpec/pass-ios
DRY=0
PUBLISH=0
NOTES=""
HEADLINE=""
usage() { sed -n '2,14p' "$0"; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --publish) PUBLISH=1; NOTES="${2:-}"; [ -n "$NOTES" ] || usage; shift ;;
    --headline) HEADLINE="${2:-}"; [ -n "$HEADLINE" ] || usage; shift ;;
    *) usage ;;
  esac
  shift
done
[ "$DRY" = 1 ] && [ "$PUBLISH" = 1 ] && usage
[ "$PUBLISH" = 1 ] && [ -z "$HEADLINE" ] && usage
fail() { echo "error: $1" >&2; exit 1; }

# Checked before the build, so a release that can't be published fails in seconds, not after notarization.
if [ "$PUBLISH" = 1 ]; then
  [ -s "$NOTES" ] || fail "No release notes in $NOTES."
  grep -q '^- ' "$NOTES" || fail "$NOTES should list the changes as Markdown bullets (- …)."
  command -v gh >/dev/null && gh auth status >/dev/null 2>&1 || fail "The GitHub CLI isn't signed in. Run: gh auth login"
  HEAD_SHA="$(git rev-parse HEAD)"
  gh api "repos/$REPO/commits/$HEAD_SHA" >/dev/null 2>&1 || fail "Push this commit ($HEAD_SHA) to GitHub first: the release is tagged on it."
  [ -f "$APPCAST" ] || fail "No update feed at $APPCAST."
  FE="$(git -C "$(dirname "$APPCAST")" rev-parse --show-toplevel 2>/dev/null)" || fail "$APPCAST isn't in the pass-FE repository."
  # pass-FE paths, relative to its root: ios/ may be a separate repository inside it.
  APPCAST="$(cd "$(dirname "$APPCAST")" && pwd -P)/$(basename "$APPCAST")"
  FE_FEED="${APPCAST#"$FE"/}"
  FE_PAGE="web/pass/index.html"
  PASS_PAGE="$FE/$FE_PAGE"
  [ "$FE_FEED" != "$APPCAST" ] && [ -f "$PASS_PAGE" ] || fail "No Pass page at $PASS_PAGE."
  [ "$(git -C "$FE" branch --show-current)" = main ] || fail "pass-FE isn't on main."
  FE_CHANGES="$(git -C "$FE" status --porcelain -- "$FE_FEED" "$FE_PAGE")" || fail "Couldn't read pass-FE's status."
  [ -z "$FE_CHANGES" ] || fail "pass-FE has changes to the feed or the Pass page. Commit or undo them first."
  git -C "$FE" fetch --quiet origin main
  [ "$(git -C "$FE" rev-parse HEAD)" = "$(git -C "$FE" rev-parse origin/main)" ] || fail "pass-FE main isn't the same as origin/main. Pull or push first."
  python3 -I scripts/pass-page.py "$PASS_PAGE" --version 0 --headline "$HEADLINE" --check
fi

if [ "$DRY" = 0 ]; then
  [ -z "$(git status --porcelain)" ] || fail "Commit your changes first: a release must match a commit."
  security find-identity -v -p codesigning | grep -q "Developer ID Application.*($TEAM)" || fail "No Developer ID Application certificate for team $TEAM."
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 || fail "No notary credentials called $PROFILE. Run: xcrun notarytool store-credentials $PROFILE"
  [ -f "$APPCAST" ] || fail "No update feed at $APPCAST (set APPCAST to pass-FE web/public/pass/appcast.xml)."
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
TAG="v$VERSION"
if [ "$PUBLISH" = 1 ] && gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  fail "GitHub already has a release $TAG. Raise the version (MARKETING_VERSION) first."
fi

notarize() {
  local result
  result="$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json)"
  [ "$(printf %s "$result" | plutil -extract status raw -o - -- -)" = Accepted ] || fail "Apple didn't accept $1: $result"
}

if [ "$DRY" = 0 ]; then
  codesign --verify --deep --strict --verbose=2 "$APP"
  SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  for part in "$APP" "$APP/Contents/MacOS/vsp" "$APP/Contents/PlugIns/VaultSpecPassAutoFillMac.appex" \
              "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app" "$SPARKLE/XPCServices/Downloader.xpc" "$SPARKLE/XPCServices/Installer.xpc"; do
    [ -e "$part" ] || fail "$part is missing."
    ENT="$(codesign -d --entitlements - --xml "$part" 2>/dev/null || true)"
    case "$ENT" in *get-task-allow*) fail "$part can be debugged." ;; esac
    FLAGS="$(codesign -dv "$part" 2>&1)"
    case "$FLAGS" in *runtime*) ;; *) fail "$part has no hardened runtime." ;; esac
    case "$FLAGS" in *"TeamIdentifier=$TEAM"*) ;; *) fail "$part isn't signed by team $TEAM." ;; esac
  done
  /usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$APP/Contents/Info.plist" >/dev/null || fail "The app has no update key."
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

  # Sparkle: sign the DMG with the update key, add it to the feed, and sign the feed.
  SIGN_UPDATE="$WORK/dd/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
  [ -x "$SIGN_UPDATE" ] || fail "Sparkle's sign_update wasn't found in the build."
  SIGNATURE="$("$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" -p "$OUT/$NAME.dmg")" || fail "Couldn't sign the DMG for Sparkle (is the update key in the Keychain?)."
  "$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" --verify "$OUT/$NAME.dmg" "$SIGNATURE" || fail "The DMG's update signature doesn't verify."
  python3 -I scripts/appcast.py "$APPCAST" --version "$VERSION" --build "$BUILD" \
    --length "$(stat -f %z "$OUT/$NAME.dmg")" --signature "$SIGNATURE"
  "$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" "$APPCAST" >/dev/null
  "$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" --verify "$APPCAST" || fail "The update feed's signature doesn't verify."
  echo "Update feed: $APPCAST now offers $VERSION ($BUILD). Push it after the GitHub release v$VERSION has the DMG."
fi
(cd "$OUT" && shasum -a 256 "$NAME.dmg" | tee "$NAME.dmg.sha256")
echo "$OUT/$NAME.dmg"
[ "$PUBLISH" = 1 ] || exit 0

# Publishing. The GitHub release comes first, so the feed and the page never point at a DMG that isn't there.
SHA256="$(cut -d' ' -f1 "$OUT/$NAME.dmg.sha256")"
BODY="$WORK/notes.md"
{
  printf 'VaultSpec Pass %s for Mac.\n\n' "$VERSION"
  cat "$NOTES"
  printf '\nRequires macOS 26 or later. Signed with Developer ID and notarized by Apple. Open source under GPL-3.0.\n\n'
  printf '**Download:** `VaultSpec-Pass-mac.dmg` below, then drag VaultSpec Pass to Applications. If you have an earlier version, replace it in Applications.\n\n'
  printf 'SHA-256: `%s`\n' "$SHA256"
} > "$BODY"
cp "$OUT/$NAME.dmg" "$WORK/VaultSpec-Pass-mac.dmg"

echo
echo "Ready to publish VaultSpec Pass $VERSION ($BUILD):"
echo "  - GitHub release $TAG on $REPO at $(git rev-parse --short HEAD), with VaultSpec-Pass-mac.dmg"
echo "  - the update feed and the Pass page (\"Pass $VERSION for Mac: $HEADLINE\"), committed and pushed to pass-FE main"
echo "Release notes:"; sed 's/^/  | /' "$BODY"
read -r -p "Publish? [y/N] " answer
[ "$answer" = y ] || [ "$answer" = Y ] || { echo "Not published. The DMG and the updated feed are in place; undo the feed with: git -C \"$FE\" checkout -- \"$FE_FEED\""; exit 1; }

gh release create "$TAG" "$WORK/VaultSpec-Pass-mac.dmg" --repo "$REPO" --target "$(git rev-parse HEAD)" \
  --title "VaultSpec Pass $VERSION for Mac" --notes-file "$BODY"
UPLOADED="$(gh release view "$TAG" --repo "$REPO" --json assets -q '.assets[] | select(.name == "VaultSpec-Pass-mac.dmg") | .size')"
[ "$UPLOADED" = "$(stat -f %z "$OUT/$NAME.dmg")" ] || fail "The uploaded DMG isn't the right size ($UPLOADED). Check the release before pushing the feed."

python3 -I scripts/pass-page.py "$PASS_PAGE" --version "$VERSION" --headline "$HEADLINE"
git -C "$FE" add -- "$FE_FEED" "$FE_PAGE"
git -C "$FE" commit --quiet -m "Pass $VERSION for Mac: update feed and Pass page" -- "$FE_FEED" "$FE_PAGE"
git -C "$FE" push --quiet origin main
echo "Published: https://github.com/$REPO/releases/tag/$TAG"
echo "The feed and the Pass page go live when pass-FE main deploys."
