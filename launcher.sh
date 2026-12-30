#!/bin/bash
# VedaBase.app entry point: copy the Windows setup to the user's Library once, then run it.
R="$(cd "$(dirname "$0")/../Resources" && pwd)"
D="$HOME/Library/Application Support/VedaBase"

if [ "$(uname -m)" = arm64 ] && ! arch -x86_64 /usr/bin/true 2>/dev/null; then
  osascript -e 'display alert "VedaBase needs Rosetta" message "Open Terminal, run:\n\nsoftwareupdate --install-rosetta\n\nthen open VedaBase again."'
  exit 1
fi

# Fixed Windows username, so paths inside the setup match on every Mac.
export USER=vedabase LOGNAME=vedabase
export WINEPREFIX="$D/prefix" WINEDEBUG=-all MVK_CONFIG_LOG_LEVEL=0
export WINEDLLOVERRIDES="winemenubuilder.exe,mscoree,mshtml=d"

if [ ! -d "$WINEPREFIX" ]; then
  osascript -e 'display notification "Setting up for first use. This can take a minute." with title "VedaBase"'
  mkdir -p "$D"
  rm -rf "$D/prefix.tmp"
  if ! cp -Rc "$R/prefix" "$D/prefix.tmp" 2>/dev/null; then
    rm -rf "$D/prefix.tmp"
    cp -R "$R/prefix" "$D/prefix.tmp" || {
      osascript -e 'display alert "VedaBase could not finish setting up" message "Check that there is at least 2 GB of free space, then try again."'
      exit 1
    }
  fi
  mkdir -p "$D/prefix.tmp/dosdevices"
  ln -s ../drive_c "$D/prefix.tmp/dosdevices/c:"
  ln -s / "$D/prefix.tmp/dosdevices/z:"
  mv "$D/prefix.tmp" "$WINEPREFIX"
fi

cd "$WINEPREFIX/drive_c/Bhaktivedanta VedaBase 2003" || exit 1
exec "$R/wine/bin/wine" Views.exe 'Nfo\Bhaktivedanta Vedabase 2003.nfo' >"$D/last-run.log" 2>&1
