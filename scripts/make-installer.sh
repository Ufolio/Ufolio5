#!/bin/bash
# The installer disk image for an app already built: make-installer.sh <path/to/App.app> <out.dmg>
# Its own step, so the release can make it apart from the update zip and the signing key (dmgbuild comes from pip, and
# whatever a pip package runs at install could change files next to it).
set -euo pipefail
[ $# -eq 2 ] || { echo "usage: make-installer.sh <path/to/App.app> <out.dmg>" >&2; exit 2; }
APP="$1"
DMG="$2"
# Its helpers by full path: run from anywhere but the repository, scripts/… was not found.
HERE="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="$(basename "$APP" .app)"
WORK="$(dirname "$DMG")"
rm -f "$DMG"
# Checked from / so nothing in the current folder can be imported in its place. (Not -I: that also hides a
# `pip3 install --user` dmgbuild, and the installer would quietly be the plain one.)
if (cd / && python3 -c "import dmgbuild") 2>/dev/null; then
  # The styled installer: drag Ufolio onto Applications over a custom background.
  echo "  making installer window"
  ART="$WORK/dmg-art"
  swift "$HERE/make-dmg-background.swift" "$ART" >/dev/null
  tiffutil -cathidpicheck "$ART/background.png" "$ART/background@2x.png" -out "$ART/background.tiff" 2>/dev/null
  # (Through make-dmg.py: it adds the bookmark the macOS 26 Finder needs to show the picture.)
  python3 "$HERE/make-dmg.py" "$HERE/dmg-settings.py" "$APP_NAME" "$DMG" \
    app="$APP" background="$ART/background.tiff" >/dev/null
else
  # Plain fallback when dmgbuild isn't installed (pip3 install dmgbuild).
  # Said clearly: a plain build-app.sh used to make the plain one without a warning that stood out.
  echo "  ⚠ dmgbuild isn't installed: making the PLAIN installer, not the styled one (pip3 install --user dmgbuild)" >&2
  STAGE="$WORK/dmg"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
  rm -rf "$STAGE"
fi
