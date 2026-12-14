#!/bin/zsh
# Builds Phasma.app from the Swift package. Usage: scripts/bundle.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
[[ "$CONFIG" == release || "$CONFIG" == debug ]] || { echo "Use debug or release." >&2; exit 2; }
swift build --disable-automatic-resolution -j 2 -c "$CONFIG" --product Phasma
BIN="$(swift build --disable-automatic-resolution -j 2 -c "$CONFIG" --show-bin-path)/Phasma"

mkdir -p build
STAGING="$(mktemp -d "$PWD/build/.bundle.XXXXXX")"
trap 'rm -rf -- "$STAGING"' EXIT
APP="$STAGING/Phasma.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Phasma"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp LICENSE NOTICE "$APP/Contents/Resources/"
# A private identifier for test launches, so they never collide with an installed Phasma:
#   PHASMA_BUNDLE_ID=com.bsuite.phasma.dev scripts/bundle.sh debug
if [[ -n "${PHASMA_BUNDLE_ID:-}" ]]; then
    plutil -replace CFBundleIdentifier -string "$PHASMA_BUNDLE_ID" "$APP/Contents/Info.plist"
fi

ICON="$PWD/Design/AppIcon/final/Phasma.icon"
xcrun actool --compile "$STAGING" --app-icon Phasma --platform macosx \
    --minimum-deployment-target 26.0 --output-partial-info-plist "$STAGING/partial.plist" "$ICON"
cp "$STAGING/Assets.car" "$STAGING/Phasma.icns" "$APP/Contents/Resources/"
plutil -replace CFBundleIconName -string Phasma "$APP/Contents/Info.plist"
plutil -replace CFBundleIconFile -string Phasma "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
xattr -cr "$APP"
codesign --force --sign - "$APP"
codesign --verify --strict --deep "$APP"

# Leave the previous build in place until the new app has passed verification.
if [[ -e build/Phasma.app ]]; then mv build/Phasma.app "$STAGING/previous.app"; fi
mv "$APP" build/Phasma.app
echo "Built build/Phasma.app"
