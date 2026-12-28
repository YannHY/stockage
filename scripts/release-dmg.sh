#!/bin/zsh
# Crée build/Stockage-<version>.dmg, signé « Developer ID Application », notarisé par Apple et agrafé,
# prêt à joindre à une release GitHub.
#
#   1. compile Stockage en Release, universel (Apple silicon et Intel) ;
#   2. signe l'app avec le runtime renforcé (exigé par la notarisation) et un horodatage ;
#   3. crée le DMG (l'app et un raccourci vers Applications), le signe, le fait notariser et agrafe le ticket.
#
# Prérequis : le certificat « Developer ID Application » dans le trousseau et le profil notarytool
# (par défaut voix-notary, ou STOCKAGE_NOTARY_PROFILE) dans login.keychain-db.
# La version vient de CFBundleShortVersionString dans Resources/Info.plist.
#
# Usage : scripts/release-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

profile="${STOCKAGE_NOTARY_PROFILE:-voix-notary}"
notary_keychain="${STOCKAGE_NOTARY_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

identity="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
[[ -n $identity ]] || { print -u2 "Aucun certificat « Developer ID Application » dans le trousseau."; exit 1; }
xcrun notarytool history --keychain-profile "$profile" --keychain "$notary_keychain" >/dev/null 2>&1 \
    || { print -u2 "Profil notarytool « $profile » introuvable dans $notary_keychain."; exit 1; }

# 1. Compilation universelle.
swift build -c release --arch arm64 --arch x86_64
bin="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
app="$stage/dmg/Stockage.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$bin/Stockage" "$app/Contents/MacOS/Stockage"
cp "$bin/stockage-cli" "$app/Contents/Helpers/stockage"
cp Resources/Info.plist "$app/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] || swift scripts/make-icon.swift Resources
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
print "Stockage $version — $(lipo -archs "$app/Contents/MacOS/Stockage")"

# 2. Signature Developer ID, runtime renforcé : l'outil en ligne de commande, puis l'app qui le contient.
codesign --force --timestamp --options runtime --sign "$identity" \
    --identifier fr.ralentirtravaux.stockage.cli "$app/Contents/Helpers/stockage"
codesign --force --timestamp --options runtime --sign "$identity" "$app"
codesign --verify --strict --verbose=2 "$app"

# 3. DMG signé, notarisé, agrafé.
ln -s /Applications "$stage/dmg/Applications"
dmg="build/Stockage-$version.dmg"
mkdir -p build
hdiutil create -volname "Stockage" -srcfolder "$stage/dmg" -fs HFS+ -format UDZO \
    -imagekey zlib-level=9 -ov "$dmg" >/dev/null
codesign --force --timestamp --sign "$identity" "$dmg"
xcrun notarytool submit "$dmg" --keychain-profile "$profile" --keychain "$notary_keychain" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"

print "✓ $dmg"
print "Publier : gh release create v$version $dmg --title \"Stockage $version\""
