#!/bin/zsh
# Builds build/HingeHue.app.
#   ./build.sh            build only
#   ./build.sh --run      build, quit any running copy, and launch
#   ./build.sh --install  build, copy to ~/Applications, and launch from there
set -euo pipefail
cd "$(dirname "$0")"

APP=build/HingeHue.app
VERSION=2.0

# App icon (generated once, then cached in Resources/)
if [[ ! -f Resources/AppIcon.icns ]]; then
  mkdir -p Resources build
  swift Tools/make_icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -target arm64-apple-macos14 \
  Sources/*.swift \
  -framework AppKit -framework SwiftUI -framework IOKit -framework ScreenCaptureKit \
  -framework ServiceManagement -framework Carbon \
  -o "$APP/Contents/MacOS/HingeHue"

cp Resources/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>HingeHue</string>
  <key>CFBundleDisplayName</key><string>HingeHue</string>
  <key>CFBundleIdentifier</key><string>local.hingehue</string>
  <key>CFBundleExecutable</key><string>HingeHue</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature with a fixed designated requirement, so the Screen Recording
# permission survives rebuilds instead of resetting every time the binary changes.
codesign --force --sign - --identifier local.hingehue \
  --requirements '=designated => identifier "local.hingehue"' "$APP"
echo "Built $PWD/$APP"

case "${1:-}" in
  --run)
    pkill -x HingeHue || true; sleep 0.5
    open "$APP" ;;
  --install)
    pkill -x HingeHue || true; sleep 0.5
    mkdir -p ~/Applications
    rm -rf ~/Applications/HingeHue.app
    cp -R "$APP" ~/Applications/
    open ~/Applications/HingeHue.app
    echo "Installed to ~/Applications/HingeHue.app" ;;
esac
