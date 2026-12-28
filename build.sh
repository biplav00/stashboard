#!/bin/zsh
# Builds build/Stashboard.app.  Flags: --test runs the self-test first, --dmg also makes build/Stashboard-<version>.dmg
# Version: $VERSION if set (CI sets it from the git tag), else derived from the latest tag.
set -euo pipefail
cd "$(dirname "$0")"
VERSION=${VERSION:-$(git describe --tags --always 2>/dev/null | sed 's/^v//' || echo 0.0.0)}
APP=build/Stashboard.app

mkdir -p build
if [[ " $* " == *" --test "* ]]; then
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
  <key>NSDesktopFolderUsageDescription</key><string>Stashboard keeps its own copy of files you copy, so you can paste them after the original is gone.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Stashboard keeps its own copy of files you copy, so you can paste them after the original is gone.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Stashboard keeps its own copy of files you copy, so you can paste them after the original is gone.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Stashboard keeps its own copy of files you copy, so you can paste them after the original is gone.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>Stashboard keeps its own copy of files you copy, so you can paste them after the original is gone.</string>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict></plist>
PLIST
# A stable local cert keeps the Accessibility grant across rebuilds; without it (CI) sign ad-hoc.
# One-time setup: a self-signed code-signing cert named "Stashboard Dev" in the login keychain.
# Release DMGs and an expired cert fall back to ad-hoc.
SIGN_ID=-
if [[ " $* " != *" --dmg "* ]] && security find-certificate -c "Stashboard Dev" -p 2>/dev/null | openssl x509 -checkend 0 -noout >/dev/null 2>&1; then
  SIGN_ID=$(security find-identity -p codesigning | awk '/"Stashboard Dev"/ {print $2; exit}')
fi
codesign --force --sign "${SIGN_ID:--}" $APP
echo "Built $PWD/$APP ($VERSION)"

if [[ " $* " == *" --dmg "* ]]; then
  # Drag-to-install DMG: the app next to an Applications shortcut.
  rm -rf build/dmg && mkdir build/dmg && cp -R $APP build/dmg/ && ln -s /Applications build/dmg/Applications
  hdiutil create -volname "Stashboard $VERSION" -srcfolder build/dmg -ov -format UDZO "build/Stashboard-$VERSION.dmg" >/dev/null
  echo "Built $PWD/build/Stashboard-$VERSION.dmg"
fi
