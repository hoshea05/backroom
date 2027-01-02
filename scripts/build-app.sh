#!/bin/zsh
# Build Backroom.app (release) into dist/.
# Optional: --dmg packages dist/Backroom-<VERSION>-mac.dmg; --install copies it to /Applications
# and keeps the version that was there in ~/Backroom-backups.
# ARCH=arm64 builds for Apple silicon on an Intel Mac, as the release does.
set -euo pipefail
cd "${0:A:h}/.."
VERSION="${VERSION:-0.5.6}"
# BETA=1 builds Backroom Beta, an app beside the real one with data of its own in ~/.backroom-beta.
# --install puts it into ~/Applications. scripts/beta-sample.py fills it with made-up projects.
NAME=Backroom ID=io.github.backroom APPS=/Applications
if [[ -n "${BETA:-}" ]]; then NAME="Backroom Beta" ID=io.github.backroom.beta APPS="$HOME/Applications"; fi
build=(swift build -c release ${ARCH:+--arch} ${ARCH:-})
$build
APP="dist/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$($build --show-bin-path)/Backroom" "$APP/Contents/MacOS/Backroom"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R docs/manual "$APP/Contents/Resources/Manual"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>${NAME}</string>
  <key>CFBundleDisplayName</key><string>${NAME}</string>
  <key>CFBundleIdentifier</key><string>${ID}</string>
  <key>CFBundleExecutable</key><string>Backroom</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
# Sign with a stable identity so macOS keeps folder-access approvals across rebuilds.
# Uses $SIGN_IDENTITY, else the first "Apple Development" identity, else ad-hoc.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')}"
if [[ -n "$IDENTITY" ]]; then
  codesign --force --sign "$IDENTITY" "$APP"
  echo "Signed with a stable identity"
else
  codesign --force --sign - "$APP"
  echo "Signed ad-hoc (folder approvals may be asked again after rebuilds)"
fi
codesign --verify --strict "$APP"
echo "Built $APP ($VERSION)"
for arg in "$@"; do
  case "$arg" in
    --install)
      if [[ -d "$APPS/$NAME.app" ]]; then
        OLD="$HOME/Backroom-backups/${NAME// /-}-$(date +%Y%m%d-%H%M%S).app"
        mkdir -p "${OLD:h}"
        mv "$APPS/$NAME.app" "$OLD"
        echo "Moved the old version to $OLD"
      fi
      mkdir -p "$APPS"
      ditto "$APP" "$APPS/$NAME.app"
      echo "Installed $APPS/$NAME.app"
      ;;
    --dmg)
      DMG="dist/${NAME// /-}-${VERSION}-mac.dmg"
      rm -f "$DMG"
      hdiutil create -volname "$NAME" -srcfolder "$APP" -ov -format UDZO "$DMG" >/dev/null
      echo "Packaged $DMG"
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done
