#!/bin/bash
# Build reader/build/VedaBase Reader.app. Run convert.py first to make library.db (and pictures.py before it, for the plates).
set -euo pipefail
cd "$(dirname "$0")"
APP="build/VedaBase Reader.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/icon.iconset
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos15 Sources/*.swift -o "$APP/Contents/MacOS/Reader"
cp library.db "$APP/Contents/Resources/"
# Printed covers, named by book code (covers/Bg.jpg), from vedabase.io. They are BBT's, so they stay out of the repository.
if [ -d covers ]; then cp -R covers "$APP/Contents/Resources/"; fi
# The plates of the 1972 Srimad-Bhagavatam, saved by pictures.py.
if [ -d "../pictures/Srimad-Bhagavatam 1972" ]; then cp -R "../pictures/Srimad-Bhagavatam 1972" "$APP/Contents/Resources/pictures"; fi
for f in INDEVR20 RMDEVA INBENR11 INBENI11; do cp "../source/Fonts/$f.TTF" "$APP/Contents/Resources/$f.ttf"; done

swift ../icon.swift build/icon.png
for n in 16 32 128 256 512; do
  sips -z $n $n build/icon.png --out build/icon.iconset/icon_${n}x$n.png >/dev/null
  sips -z $((n*2)) $((n*2)) build/icon.png --out build/icon.iconset/icon_${n}x$n@2x.png >/dev/null
done
iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/icon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>VedaBase Reader</string>
  <key>CFBundleIdentifier</key><string>local.vedabase.reader</string>
  <key>CFBundleExecutable</key><string>Reader</string>
  <key>CFBundleIconFile</key><string>icon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
