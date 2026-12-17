#!/bin/zsh
# Build Backroom.app (release) into dist/, ad-hoc signed. Optional: --install copies it to ~/Applications.
set -euo pipefail
cd "${0:A:h}/.."
VERSION="${VERSION:-0.1.0}"
swift build -c release
APP=dist/Backroom.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Backroom "$APP/Contents/MacOS/Backroom"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Backroom</string>
  <key>CFBundleDisplayName</key><string>Backroom</string>
  <key>CFBundleIdentifier</key><string>io.github.backroom</string>
  <key>CFBundleExecutable</key><string>Backroom</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Built $APP ($VERSION)"
if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Backroom.app
  ditto "$APP" ~/Applications/Backroom.app
  echo "Installed ~/Applications/Backroom.app"
fi
