#!/bin/bash
# Builds dist/TokenDiet.app (universal) and dist/TokenDiet.dmg.
#
# Signing is ad hoc unless SIGN_IDENTITY is set (hardened runtime + timestamp).
# With NOTARY_KEY (path to the .p8), NOTARY_KEY_ID and NOTARY_ISSUER also set,
# the app and the dmg are notarized and stapled.
# SIGN_KEYCHAIN picks the keychain that holds the identity.
# SCRATCH_PATH overrides the SwiftPM build directory.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=1.0.0
APP=dist/TokenDiet.app
DMG=dist/TokenDiet.dmg
BUILD=(swift build -c release --arch arm64 --arch x86_64 --scratch-path "${SCRATCH_PATH:-.build}")

notarize=0
if [[ -n "${NOTARY_KEY:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER:-}" ]]; then
    [[ -n "${SIGN_IDENTITY:-}" ]] || { echo "Notarizing needs SIGN_IDENTITY (a Developer ID Application identity)." >&2; exit 1; }
    notarize=1
fi

sign() {
    if [[ -n "${SIGN_IDENTITY:-}" ]]; then
        codesign --force --options runtime --timestamp ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} --sign "$SIGN_IDENTITY" "$1"
    else
        codesign --force --sign - "$1"
    fi
}

submit() {
    xcrun notarytool submit "$1" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" --wait
}

"${BUILD[@]}"
BIN=$("${BUILD[@]}" --show-bin-path)

rm -rf "$APP" "$DMG"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/TokenDiet" "$APP/Contents/MacOS/TokenDiet"
# Drop debug symbol tables, which record the builder's local paths.
strip -S "$APP/Contents/MacOS/TokenDiet"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>TokenDiet</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>dev.tokendiet.app</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>TokenDiet</string>
    <key>CFBundleDisplayName</key><string>Token Diet</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><false/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Brian Nguyen Thai Huy. MIT License.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

sign "$APP"
codesign --verify --strict "$APP"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

if (( notarize )); then
    ditto -c -k --keepParent "$APP" "$STAGE/TokenDiet.zip"
    submit "$STAGE/TokenDiet.zip"
    xcrun stapler staple "$APP"
    rm "$STAGE/TokenDiet.zip"
fi

mkdir "$STAGE/root"
ditto "$APP" "$STAGE/root/TokenDiet.app"
ln -s /Applications "$STAGE/root/Applications"
# -srcfolder never mounts a Finder window.
hdiutil create -volname "Token Diet" -srcfolder "$STAGE/root" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --timestamp ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} --sign "$SIGN_IDENTITY" "$DMG"
fi
if (( notarize )); then
    submit "$DMG"
    xcrun stapler staple "$DMG"
fi

echo "Built $APP and $DMG ($(lipo -archs "$APP/Contents/MacOS/TokenDiet"))"
