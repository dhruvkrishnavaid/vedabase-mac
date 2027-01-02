#!/bin/bash
# Build dist/VedaBase.app and dist/VedaBase.dmg from build/prefix and build/wine.
set -euo pipefail
cd "$(dirname "$0")"
ME="$(id -un)"
APP="build/stage/VedaBase.app"
RES="$APP/Contents/Resources"

rm -rf build/stage dist/VedaBase.dmg
mkdir -p "$APP/Contents/MacOS" "$RES" dist
cp -Rc "build/wine/Wine Devel.app/Contents/Resources/wine" "$RES/wine"
cp -Rc build/prefix "$RES/prefix"
cp launcher.sh "$APP/Contents/MacOS/VedaBase"
chmod +x "$APP/Contents/MacOS/VedaBase"

# Drop installer leftovers and duplicates.
C="$RES/prefix/drive_c"
rm -rf "$C/Nfo" "$C/Fonts" "$C/Spec" "$C/Install.exe" "$C/Bhaktivedanta VedaBase 2003"/irunin.*
rm -rf "$C"/users/*/AppData/Local/Temp/*

# Remove this Mac's username, hostname and font list.
# (Already renamed when the input comes from an earlier dmg.)
[ -d "$C/users/$ME" ] && mv "$C/users/$ME" "$C/users/vedabase"
for f in "$RES"/prefix/{system,user,userdef}.reg; do
  LC_ALL=C sed -i '' \
    -e '/="Z:\\\\/d' \
    -e "s/users\\\\\\\\$ME/users\\\\\\\\vedabase/g" \
    -e 's/^"ComputerName"=.*/"ComputerName"="VEDABASE"/' \
    -e 's/^"LOGONSERVER"=.*/"LOGONSERVER"="\\\\\\\\VEDABASE"/' \
    -e 's/^"USERDOMAIN"=.*/"USERDOMAIN"="VEDABASE"/' \
    -e 's/^"USERNAME"=.*/"USERNAME"="vedabase"/' \
    -e 's/^"Hostname"=.*/"Hostname"="vedabase"/' "$f"
done

# Links leaving the bundle break the signature; launcher.sh creates them.
rm -rf "$RES/prefix/dosdevices"

# Icon (redrawn in icon.swift; the original is a tiny bitmap).
swift icon.swift build/stage/icon.png
mkdir build/stage/icon.iconset
for n in 16 32 128 256 512; do
  sips -z $n $n build/stage/icon.png --out build/stage/icon.iconset/icon_${n}x$n.png >/dev/null
  sips -z $((n*2)) $((n*2)) build/stage/icon.png --out build/stage/icon.iconset/icon_${n}x$n@2x.png >/dev/null
done
iconutil -c icns build/stage/icon.iconset -o "$RES/icon.icns"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>VedaBase</string>
  <key>CFBundleIdentifier</key><string>local.vedabase.mac</string>
  <key>CFBundleExecutable</key><string>VedaBase</string>
  <key>CFBundleIconFile</key><string>icon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- The launcher opens no window (Wine does), so keep it out of the Dock to stop the endless bounce. -->
  <key>LSUIElement</key><true/>
</dict></plist>
EOF

codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

mkdir build/stage/dmg
mv "$APP" build/stage/dmg/
ln -s /Applications build/stage/dmg/Applications
cat > "build/stage/dmg/How to install.txt" <<'EOF'
1. Drag VedaBase onto Applications.
2. Open VedaBase from Applications.
3. The first time, macOS will warn that it cannot verify the app. This is expected:
   the warning appears because this app is not registered with Apple. If you got this
   file from someone you trust, it is safe to allow it:
   click "Done", open System Settings > Privacy & Security, scroll down,
   click "Open Anyway", then open VedaBase again.

The first start takes a little longer.
On Apple Silicon Macs, VedaBase may ask you to install Rosetta first.

Runs on Wine (LGPL): https://github.com/Gcenx/macOS_Wine_builds
EOF

# Window background and layout: built on a writable image, arranged by Finder, then compressed.
mkdir build/stage/dmg/.background
cp assets/background.png build/stage/dmg/.background/
if [ -d /Volumes/VedaBase ]; then echo "Eject the VedaBase disk first." >&2; exit 1; fi
# Finder records this image's path in the dmg, so keep it outside the home folder.
RW="$(mktemp -d)/rw.dmg"
hdiutil create -volname VedaBase -srcfolder build/stage/dmg -fs HFS+ -format UDRW -size 2400m "$RW"
hdiutil attach -noautoopen "$RW" >/dev/null
osascript <<'EOS'
tell application "Finder"
  tell disk "VedaBase"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    -- 1200 x 500 photo, plus the title bar
    set bounds of container window to {200, 150, 1400, 678}
    set opts to icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:background.png"
    set position of item "VedaBase.app" of container window to {560, 190}
    set position of item "Applications" of container window to {900, 190}
    set position of item "How to install.txt" of container window to {730, 340}
    update without registering applications
    delay 3
    close
  end tell
end tell
EOS
sync
hdiutil detach /Volumes/VedaBase >/dev/null
hdiutil convert "$RW" -format ULFO -ov -o dist/VedaBase.dmg
rm "$RW"
