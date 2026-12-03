#!/bin/zsh
# Builds Stashboard.app into build/. Usage: ./build.sh  (add --test to run the self-test first)
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(cat VERSION)
APP=build/Stashboard.app

mkdir -p build
if [[ "${1:-}" == "--test" ]]; then
  swiftc -Onone Sources/*.swift -o build/selftest
  build/selftest --selftest
fi

rm -rf $APP && mkdir -p $APP/Contents/{MacOS,Resources} build/AppIcon.iconset
# Universal binary: runs on Apple silicon and Intel.
swiftc -O -target arm64-apple-macos14 Sources/*.swift -o build/arm64
swiftc -O -target x86_64-apple-macos14 Sources/*.swift -o build/x86_64
lipo -create build/arm64 build/x86_64 -output $APP/Contents/MacOS/Stashboard

for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/AppIcon.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o $APP/Contents/Resources/AppIcon.icns

cat > $APP/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.biplav00.stashboard</string>
  <key>CFBundleName</key><string>Stashboard</string>
  <key>CFBundleDisplayName</key><string>Stashboard</string>
  <key>CFBundleExecutable</key><string>Stashboard</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict></plist>
PLIST
codesign --force --sign - $APP
echo "Built $PWD/$APP ($VERSION)"
