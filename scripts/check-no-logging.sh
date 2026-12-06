#!/bin/bash
# Fails if app code logs anything: no log, crash report or console line may carry a secret (PLAN-developer.md,
# security model). The vsp command line is left out, since printing is its output. A line that must log can say why
# with a trailing "// log-safe: <reason>".
set -euo pipefail
cd "$(dirname "$0")/.."
found="$(grep -rnE '\b(print|debugPrint|dump|NSLog|os_log)\(|\bLogger\(|\blogger\.' --include='*.swift' \
  PassCore/Sources/PassCore Mac Shared VaultSpecPass AutoFill MacAutoFill SafariExtension 2>/dev/null | grep -v 'log-safe:' || true)"
if [ -n "$found" ]; then
  echo "Logging in app code (mark a line '// log-safe: <reason>' if it can never carry a secret):" >&2
  echo "$found" >&2
  exit 1
fi
echo "No logging in app code."
