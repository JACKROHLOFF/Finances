#!/usr/bin/env bash
# Renders the app's screens with sample data and saves window-only PNGs to ./screenshots.
#
# Uses the debug build's demo mode (Sources/FinanceTracker/DemoData.swift), which never reads or writes a
# real vault. The app captures its own window through ScreenCaptureKit, so Liquid Glass looks exactly as it
# does on screen and no Screen Recording permission is needed. Runs the same way on a Mac and on CI.
#
#   ./scripts/screenshots.sh                        # every screen
#   ./scripts/screenshots.sh overview lock-dark     # only these
#   OUT=/tmp/shots ./scripts/screenshots.sh         # somewhere else
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/toolchain.sh

OUT="${OUT:-screenshots}"
APP=build/FinanceTracker-Demo.app

#  name                settings
SHOTS="
overview            FT_DEMO=overview FT_DEMO_APPEARANCE=light
overview-cash       FT_DEMO=overview FT_DEMO_BUCKET=cash FT_DEMO_APPEARANCE=light
overview-dark       FT_DEMO=overview FT_DEMO_BUCKET=credit FT_DEMO_APPEARANCE=dark
activity            FT_DEMO=activity FT_DEMO_APPEARANCE=light
activity-inspector  FT_DEMO=activity FT_DEMO_INSPECT=1 FT_DEMO_APPEARANCE=light
activity-dark       FT_DEMO=activity FT_DEMO_INSPECT=1 FT_DEMO_APPEARANCE=dark
accounts            FT_DEMO=accounts FT_DEMO_APPEARANCE=light
lock                FT_DEMO=lock FT_DEMO_APPEARANCE=light
lock-dark           FT_DEMO=lock FT_DEMO_APPEARANCE=dark
onboarding          FT_DEMO=onboarding FT_DEMO_APPEARANCE=light
"

swift build -q --product FinanceTracker
BIN="$(swift build --show-bin-path)/FinanceTracker"

# A real bundle, launched through Launch Services, so the window comes up focused the way it does for you.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$OUT"
cp "$BIN" "$APP/Contents/MacOS/FinanceTracker"
sed "s/\$(BUNDLE_ID)/io.github.jackrohloff.finances.alpha.demo/" App/Info.plist > "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null

failed=0
while read -r name settings; do
  [ -n "$name" ] || continue
  if [ $# -gt 0 ] && [[ " $* " != *" $name "* ]]; then continue; fi
  envs=()
  for kv in $settings; do envs+=(--env "$kv"); done
  shot="$PWD/$OUT/$name.png"
  rm -f "$shot"

  # The app quits by itself after capturing; the watchdog only catches a hang.
  open -n -W "${envs[@]}" --env "FT_DEMO_SNAPSHOT=$shot" "$APP" --args -ApplePersistenceIgnoreState YES &
  opener=$!
  for _ in $(seq 1 80); do kill -0 "$opener" 2>/dev/null || break; sleep 0.25; done
  if kill -0 "$opener" 2>/dev/null; then pkill -f "$APP/Contents/MacOS/FinanceTracker" || true; fi
  wait "$opener" 2>/dev/null || true

  if [ -s "$shot" ]; then echo "  $OUT/$name.png"; else echo "  $name: no image" >&2; failed=1; fi
done <<< "$SHOTS"
exit $failed
