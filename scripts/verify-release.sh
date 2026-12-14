#!/bin/zsh
# Check the actual unpacked app against the source that produced it.
set -euo pipefail
[[ $# == 1 ]] || { echo "Usage: scripts/verify-release.sh path/to/Phasma.app" >&2; exit 2; }
APP="${1:A}"
cd "${0:A:h:h}"
fail() { echo "Release check failed. $1" >&2; exit 1; }
BIN="$APP/Contents/MacOS/Phasma"
INFO="$APP/Contents/Info.plist"
RES="$APP/Contents/Resources"
[[ -x "$BIN" && -s "$INFO" ]] || fail "Missing executable or Info.plist."
plutil -lint "$INFO"
[[ "$(plutil -extract CFBundleIconName raw "$INFO")" == Phasma ]] || fail "Unexpected app icon."
[[ "$(plutil -extract CFBundleIconFile raw "$INFO")" == Phasma ]] || fail "Unexpected icon fallback."
[[ "$(plutil -extract UTExportedTypeDeclarations.0.UTTypeIdentifier raw "$INFO")" == com.bsuite.phasma.project ]] || fail "Missing project type."
for key in CFBundleIdentifier CFBundleExecutable CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion; do
    [[ "$(plutil -extract "$key" raw "$INFO")" == "$(plutil -extract "$key" raw Resources/Info.plist)" ]] || fail "Unexpected $key."
done
[[ "$(lipo -archs "$BIN")" == arm64 ]] || fail "Expected Apple silicon."
for file in Assets.car Phasma.icns LICENSE NOTICE; do
    [[ -s "$RES/$file" ]] || fail "Missing $file."
done
for file in LICENSE NOTICE; do
    cmp "$file" "$RES/$file" || fail "Bundled $file differs from source."
done
codesign --verify --deep --strict "$APP"
signature="$(codesign -dv --verbose=2 "$APP" 2>&1)"
grep -Fxq "Signature=adhoc" <<< "$signature" || fail "Expected ad hoc signing."
grep -Fxq "Identifier=com.bsuite.phasma" <<< "$signature" || fail "Unexpected signing identifier."
if LC_ALL=C grep -rqaF -e "$HOME" -e "$PWD" -e '/Users/' "$APP"; then
    fail "Found a local path in the app."
fi
