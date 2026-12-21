#!/bin/bash
# The installer disk image for an app already built: make-installer.sh <path/to/App.app> <out.dmg>
# Its own step, so the release can make it apart from the update zip and the signing key (dmgbuild comes from pip, and
# whatever a pip package runs at install could change files next to it).
set -euo pipefail
APP="$1"
DMG="$2"
APP_NAME="$(basename "$APP" .app)"
WORK="$(dirname "$DMG")"
rm -f "$DMG"
if python3 -c "import dmgbuild" 2>/dev/null; then
  # The styled installer: drag Ufolio onto Applications over a custom background.
  echo "  making installer window"
  ART="$WORK/dmg-art"
  swift scripts/make-dmg-background.swift "$ART" >/dev/null
  tiffutil -cathidpicheck "$ART/background.png" "$ART/background@2x.png" -out "$ART/background.tiff" 2>/dev/null
  # (Through make-dmg.py: it adds the bookmark the macOS 26 Finder needs to show the picture.)
  python3 scripts/make-dmg.py scripts/dmg-settings.py "$APP_NAME" "$DMG" \
    app="$APP" background="$ART/background.tiff" >/dev/null
else
  # Plain fallback when dmgbuild isn't installed (pip3 install dmgbuild).
  echo "  making plain installer disk image (install dmgbuild for the styled one)"
  STAGE="$WORK/dmg"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
  rm -rf "$STAGE"
fi
