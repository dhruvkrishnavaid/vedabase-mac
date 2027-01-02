#!/bin/bash
# Build dist/VedaBase-2.2.dmg (or the number in VERSION) without books.
# "package.sh --with-books" puts the library inside the app, as the releases have it. The books are BBT's: share that one
# only with their permission.
set -euo pipefail
cd "$(dirname "$0")"
export VERSION="${VERSION:-2.2}"
OUT="../dist/VedaBase-$VERSION.dmg"
STAGE=build/dmg
VOLUME="VedaBase"

if [ "${1:-}" = --with-books ]; then
  [ -f library.db ] || [ -f "build/VedaBase Library/library.db" ] || { echo "Run convert.py first to make library.db." >&2; exit 1; }
  OUT="../dist/VedaBase-$VERSION-with-books.dmg"
  bash build.sh
  LIBRARY=""
else
  bash build.sh --without-books
  LIBRARY="4. The books are not part of this download. When the app asks, choose your
   \"VedaBase Library\" folder. If you don't have it, ask whoever gave you VedaBase.
"
fi

rm -rf "$STAGE" "$OUT"
mkdir -p "$STAGE/.background" ../dist
cp -R "build/VedaBase.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp ../assets/background.png "$STAGE/.background/"
cat > "$STAGE/How to install.txt" <<TXT
For Macs with Apple Silicon (M1 or later) and macOS 15 or later.

1. Drag VedaBase onto Applications.
2. Open VedaBase from Applications.
3. The first time, macOS will warn that it cannot verify the app. This is expected:
   the warning appears because this app is not registered with Apple. If you got this
   file from someone you trust, it is safe to allow it:
   click "Done", open System Settings > Privacy & Security, scroll down,
   click "Open Anyway", then open VedaBase again.
$LIBRARY
TXT

# Arranged by Finder on a writable image, then compressed. Finder records the image's path, so keep it outside the home folder.
if [ -d "/Volumes/$VOLUME" ]; then echo "Eject the $VOLUME disk first." >&2; exit 1; fi
RW="$(mktemp -d)/rw.dmg"
hdiutil create -volname "$VOLUME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -size $(( $(du -sm "$STAGE" | cut -f1) + 40 ))m "$RW" >/dev/null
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
hdiutil detach "/Volumes/$VOLUME" >/dev/null
hdiutil convert "$RW" -format ULFO -ov -o "$OUT" >/dev/null
rm "$RW"
ls -lh "$OUT"
