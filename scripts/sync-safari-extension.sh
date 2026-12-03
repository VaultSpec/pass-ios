#!/bin/bash
# Builds the VaultSpec Pass browser extension for Safari and copies it into SafariExtensionResources/, which the
# VaultSpecPassSafariMac and VaultSpecPassSafari targets bundle.
#
#   scripts/sync-safari-extension.sh                          a pass-extension checkout next to this repo
#   scripts/sync-safari-extension.sh path/to/pass-extension   one somewhere else
set -euo pipefail
cd "$(dirname "$0")/.."

EXT="${1:-../pass-extension}"
[ -f "$EXT/package.json" ] && [ -f "$EXT/scripts/build.mjs" ] || { echo "error: $EXT isn't a pass-extension checkout" >&2; exit 1; }

( cd "$EXT" && git submodule update --init && { [ -d node_modules ] || npm ci; } && npm run build:safari )
rsync -a --delete --exclude .DS_Store "$EXT/dist/safari/" SafariExtensionResources/
echo "Copied $(find SafariExtensionResources -type f | wc -l | tr -d ' ') files from $EXT/dist/safari ($(git -C "$EXT" rev-parse --short HEAD 2>/dev/null || echo 'unknown commit'))"
