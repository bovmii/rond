#!/bin/zsh
# Construit Rond.app et l'installe dans /Applications (une seule copie sur le Mac).
# L'app est assemblée dans .build/Rond.noindex : Spotlight ignore ce dossier, puis
# la copie de travail est supprimée après l'installation.
# « ./build.sh app » s'arrête avant l'installation (l'app reste dans .build/Rond.noindex).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN=".build/release/Rond"
STAGE=".build/Rond.noindex"
APP="$STAGE/Rond.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

rm -rf "$STAGE"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Rond"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Icône générée par l'app elle-même.
ICONSET="$STAGE/AppIcon.iconset"
mkdir -p "$ICONSET"
"$BIN" --icon "$STAGE/icon-1024.png" 1024 >/dev/null
for size in 16 32 128 256 512; do
  sips -z $size $size "$STAGE/icon-1024.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$STAGE/icon-1024.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Signature stable (certificat Apple Development s'il existe) : l'autorisation
# Accessibilité reste valable d'une compilation à l'autre.
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
codesign --force --sign "${IDENTITY:--}" "$APP"

if [[ "${1:-}" == "app" ]]; then
  echo "✓ $APP"
  exit 0
fi

pkill -x Rond 2>/dev/null || true
rm -rf /Applications/Rond.app
cp -R "$APP" /Applications/Rond.app
"$LSREGISTER" -u "$APP" 2>/dev/null || true
rm -rf "$STAGE"
open /Applications/Rond.app
echo "✓ Installé dans /Applications et lancé"
