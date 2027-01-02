#!/bin/bash
# Build reader/build/VedaBase.app.
# With library.db here (see convert.py, and pictures.py before it for the plates), the books go inside the app, and also into
# build/VedaBase Library for the app without them. "build.sh --without-books" makes that app, which asks for the folder.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/VedaBase.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/icon.iconset
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos15 Sources/*.swift -o "$APP/Contents/MacOS/Reader"
LIB="build/VedaBase Library"
if [ -f library.db ]; then
  rm -rf "$LIB"
  mkdir "$LIB"
  cp library.db "$LIB/"
  for f in INDEVR20 RMDEVA INBENR11 INBENI11; do cp "../source/Fonts/$f.TTF" "$LIB/$f.ttf"; done
  # Printed covers, named by book code (covers/Bg.jpg). They are BBT's, so they stay out of the repository.
  if [ -d covers ]; then cp -R covers "$LIB/"; fi
  # The pictures the text shows, out of the folders that pictures.py made.
  mkdir "$LIB/pictures"
  sqlite3 -readonly library.db "SELECT DISTINCT text FROM block WHERE kind='picture'" | while IFS= read -r f; do
    cp ../pictures/*/"$f" "$LIB/pictures/"
  done
fi  # otherwise a finished library may be there already, as on GitHub
if [ -d "$LIB" ] && [ "${1:-}" != --without-books ]; then cp -R "$LIB/" "$APP/Contents/Resources/"; fi

swift ../icon.swift build/icon.png
for n in 16 32 128 256 512; do
  sips -z $n $n build/icon.png --out build/icon.iconset/icon_${n}x$n.png >/dev/null
  sips -z $((n*2)) $((n*2)) build/icon.png --out build/icon.iconset/icon_${n}x$n@2x.png >/dev/null
done
iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/icon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>VedaBase</string>
  <key>CFBundleIdentifier</key><string>local.vedabase.reader</string>
  <key>CFBundleExecutable</key><string>Reader</string>
  <key>CFBundleIconFile</key><string>icon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION:-2.2}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
