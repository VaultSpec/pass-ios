#!/bin/bash
# An end-to-end check of automatic updates, without touching the installed VaultSpec Pass: a throwaway app
# (com.vaultspec.updatetest) with the same Sparkle setup as Pass — the real update key, a signed feed, a DMG
# signed for Sparkle, Developer ID signatures with the hardened runtime — updates itself from version 1 to 2.
#
#   scripts/test-update.sh SPARKLE_DIR
#
# SPARKLE_DIR is Sparkle's package artifact folder (with Sparkle.xcframework and bin/), e.g.
# <DerivedData>/SourcePackages/artifacts/sparkle/Sparkle after building the Mac app. Needs the Developer ID
# certificate and the update key ("vaultspec-pass") in the login Keychain. Everything happens in a temporary
# folder, with the feed served on 127.0.0.1.
set -euo pipefail
cd "$(dirname "$0")/.."
SPARKLE="${1:?usage: scripts/test-update.sh SPARKLE_DIR}"
SPARKLE="$(cd "$SPARKLE" && pwd)"
KEY="$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' Config/Mac-Info.plist)"
IDENTITY="Developer ID Application"
WORK="$(mktemp -d "${TMPDIR%/}/vaultspec-update-test.XXXXXX")"
SERVER=""
# KEEP=1 leaves the temporary folder, to look into a failure.
cleanup() {
  [ -n "$SERVER" ] && kill "$SERVER" 2>/dev/null
  pkill -f "$WORK/run/UpdateTest.app" 2>/dev/null || true
  if [ -n "${KEEP:-}" ]; then echo "Kept $WORK" >&2; else rm -rf "$WORK"; fi
  # What Sparkle and the test app keep for com.vaultspec.updatetest; nothing of Pass's.
  rm -rf "$HOME/Library/Caches/com.vaultspec.updatetest" "$HOME/Library/HTTPStorages/com.vaultspec.updatetest"
  defaults delete com.vaultspec.updatetest >/dev/null 2>&1 || true
}
trap cleanup EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

PORT=$((20000 + RANDOM % 20000))
FRAMEWORK="$SPARKLE/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
[ -d "$FRAMEWORK" ] || fail "No Sparkle.framework in $SPARKLE"

cat > "$WORK/main.swift" <<'SWIFT'
import AppKit
import Sparkle

/// Writes its version to a file, then checks for updates and installs one at once, relaunching.
/// The file is next to the folder the app is in: Sparkle relaunches it without our environment.
let marker = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appending(path: "marker").path

final class Delegate: NSObject, NSApplicationDelegate, SPUUpdaterDelegate {
    var controller: SPUStandardUpdaterController!
    func applicationDidFinishLaunching(_ notification: Notification) {
        let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        try? "\(version)\n".write(toFile: marker, atomically: true, encoding: .utf8)
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        controller.updater.automaticallyDownloadsUpdates = true
        controller.updater.checkForUpdatesInBackground()
    }
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        immediateInstallationBlock()
        return true
    }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        // "You're up to date" (1001) isn't a failure.
        if (error as NSError).code == 1001 { return }
        try? "\(error)\n".write(toFile: marker + ".error", atomically: true, encoding: .utf8)
    }
}
let delegate = Delegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
SWIFT

swiftc -O -o "$WORK/UpdateTest" -F "$(dirname "$FRAMEWORK")" -framework Sparkle \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks "$WORK/main.swift"

# A signed app at a version.
make_app() {
  local version="$1" app="$2"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
  cp "$WORK/UpdateTest" "$app/Contents/MacOS/UpdateTest"
  ditto "$FRAMEWORK" "$app/Contents/Frameworks/Sparkle.framework"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.vaultspec.updatetest</string>
<key>CFBundleName</key><string>UpdateTest</string>
<key>CFBundleExecutable</key><string>UpdateTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version.0</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>SUFeedURL</key><string>http://127.0.0.1:$PORT/appcast.xml</string>
<key>SUPublicEDKey</key><string>$KEY</string>
<key>SURequireSignedFeed</key><true/>
<key>SUVerifyUpdateBeforeExtraction</key><true/>
<key>SUEnableAutomaticChecks</key><true/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
  local s="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
  for part in "$s/XPCServices/Downloader.xpc" "$s/XPCServices/Installer.xpc" "$s/Autoupdate" "$s/Updater.app" \
              "$app/Contents/Frameworks/Sparkle.framework" "$app"; do
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$part" >/dev/null 2>&1 || fail "couldn't sign $part"
  done
  codesign --verify --deep --strict "$app" || fail "app $version doesn't verify"
}

make_app 1 "$WORK/run/UpdateTest.app"
make_app 2 "$WORK/v2/UpdateTest.app"
mkdir -p "$WORK/feed"
hdiutil create -quiet -volname UpdateTest -srcfolder "$WORK/v2" -format UDZO "$WORK/feed/UpdateTest-2.dmg"
codesign --sign "$IDENTITY" --timestamp "$WORK/feed/UpdateTest-2.dmg"

SIGN_UPDATE="$SPARKLE/bin/sign_update"
SIGNATURE="$("$SIGN_UPDATE" --account vaultspec-pass -p "$WORK/feed/UpdateTest-2.dmg")"
python3 -I scripts/appcast.py "$WORK/feed/appcast.xml" --version 2.0 --build 2 \
  --length "$(stat -f %z "$WORK/feed/UpdateTest-2.dmg")" --signature "$SIGNATURE" \
  --url "http://127.0.0.1:$PORT/UpdateTest-2.dmg"
"$SIGN_UPDATE" --account vaultspec-pass "$WORK/feed/appcast.xml" >/dev/null

(cd "$WORK/feed" && exec python3 -I -m http.server "$PORT" --bind 127.0.0.1 >"$WORK/server.log" 2>&1) &
SERVER=$!
sleep 1

MARKER="$WORK/marker"
open -n -g "$WORK/run/UpdateTest.app"
for _ in $(seq 1 90); do
  [ "$(cat "$MARKER" 2>/dev/null)" = 2 ] && break
  [ -f "$MARKER.error" ] && fail "Sparkle stopped: $(cat "$MARKER.error")"
  sleep 1
done
[ "$(cat "$MARKER" 2>/dev/null)" = 2 ] || fail "version 1 didn't update to 2 within 90 seconds"
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$WORK/run/UpdateTest.app/Contents/Info.plist")" = 2 ] || fail "the app on disk isn't version 2"
codesign --verify --deep --strict "$WORK/run/UpdateTest.app" || fail "the updated app doesn't verify"
echo "PASS: version 1 found, verified, installed and relaunched as version 2."

# A feed changed after signing must be refused: same app, feed tampered.
echo "Checking that a tampered feed is refused…"
rm -f "$MARKER" "$MARKER.error"
rm -rf "$WORK/run"; make_app 1 "$WORK/run/UpdateTest.app"
sed -i '' 's/VaultSpec Pass 2.0/VaultSpec Pass 2.0 (changed)/' "$WORK/feed/appcast.xml"
open -n -g "$WORK/run/UpdateTest.app"
for _ in $(seq 1 30); do [ -f "$MARKER.error" ] && break; sleep 1; done
pkill -f "$WORK/run/UpdateTest.app" 2>/dev/null || true
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$WORK/run/UpdateTest.app/Contents/Info.plist")" = 1 ] || fail "a tampered feed was installed"
[ -f "$MARKER.error" ] || fail "Sparkle didn't report the tampered feed"
echo "PASS: the tampered feed was refused ($(head -1 "$MARKER.error" | cut -c1-120))."
