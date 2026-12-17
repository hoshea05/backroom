#!/bin/zsh
# Rebuild assets/AppIcon.icns from assets/AppIcon.svg.
# Needs Google Chrome (renders the SVG), sips and iconutil (both ship with macOS).
set -euo pipefail
cd "${0:A:h}/.."
SVG="assets/AppIcon.svg"
ICNS="assets/AppIcon.icns"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
if [[ ! -x "$CHROME" ]]; then
  echo "Google Chrome not found. Set CHROME=/path/to/chrome and retry." >&2
  exit 1
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
MASTER="$TMP/master-1024.png"
"$CHROME" --headless=new --disable-gpu --hide-scrollbars \
  --screenshot="$MASTER" --window-size=1024,1024 \
  --default-background-color=00000000 "file://$PWD/$SVG" >/dev/null 2>&1
if [[ ! -s "$MASTER" ]]; then
  echo "Chrome did not render $SVG" >&2
  exit 1
fi
ICONSET="$TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
for spec in "16 icon_16x16" "32 icon_16x16@2x" "32 icon_32x32" "64 icon_32x32@2x" \
            "128 icon_128x128" "256 icon_128x128@2x" "256 icon_256x256" "512 icon_256x256@2x" \
            "512 icon_512x512" "1024 icon_512x512@2x"; do
  size="${spec%% *}"
  name="${spec#* }"
  if [[ "$size" == "1024" ]]; then
    cp "$MASTER" "$ICONSET/$name.png"
  else
    sips -z "$size" "$size" "$MASTER" --out "$ICONSET/$name.png" >/dev/null
  fi
done
iconutil -c icns "$ICONSET" -o "$ICNS"
echo "Wrote $ICNS"
