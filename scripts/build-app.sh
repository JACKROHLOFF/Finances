#!/usr/bin/env bash
# Builds Finances.app (release) from the Swift package and code-signs it.
#
#   ./scripts/build-app.sh                       # ad-hoc signature (fine for your own Mac)
#   SIGN_IDENTITY="Apple Development: you@example.com (TEAMID)" ./scripts/build-app.sh
#   BUNDLE_ID=com.yourname.financetracker ./scripts/build-app.sh
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/toolchain.sh

BUNDLE_ID="${BUNDLE_ID:-io.github.jackrohloff.finances.alpha}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
OUT=build
APP="$OUT/Finances.app"

swift build -c release --product FinanceTracker
BIN="$(swift build -c release --show-bin-path)/FinanceTracker"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FinanceTracker"
cp App/AppIcon.icns LICENSE "$APP/Contents/Resources/"
sed "s/\$(BUNDLE_ID)/$BUNDLE_ID/" App/Info.plist > "$APP/Contents/Info.plist"

# Apple only notarizes signatures that carry its secure timestamp.
case "$SIGN_IDENTITY" in
  "Developer ID"*) timestamp=--timestamp ;;
  *)               timestamp=--timestamp=none ;;
esac
codesign --force --options runtime "$timestamp" \
  --entitlements App/FinanceTracker.entitlements --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "Built $APP"
echo "Run it:  open $APP"
