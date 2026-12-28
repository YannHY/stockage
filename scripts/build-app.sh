#!/bin/bash
# Builds build/Stockage.app. Pass --install to copy it into /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP="build/Stockage.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
BIN="$(swift build -c release --show-bin-path)"
cp "$BIN/Stockage" "$APP/Contents/MacOS/Stockage"
# Not in MacOS/: "stockage" and "Stockage" are the same file on a case-insensitive disk.
cp "$BIN/stockage-cli" "$APP/Contents/Helpers/stockage"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] || swift scripts/make-icon.swift Resources
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# A stable identity keeps Full Disk Access granted across rebuilds
# (an ad-hoc signature changes every build, so macOS forgets the grant).
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" --identifier fr.ralentirtravaux.stockage.cli "$APP/Contents/Helpers/stockage"
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "✓ $APP"

if [[ "${1:-}" == "--install" ]]; then
    rm -rf /Applications/Stockage.app
    cp -R "$APP" /Applications/
    echo "✓ installée dans /Applications"
fi
