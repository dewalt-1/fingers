#!/bin/bash
# Builds dist/Fingers.app and dist/Fingers.zip (ready to attach to a GitHub release).
#
# Signing: ad-hoc by default, which works but makes macOS warn on first launch.
# Set SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" to sign properly,
# then notarize the zip with `xcrun notarytool submit dist/Fingers.zip --wait ...`.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Fingers.app"
VERSION="${VERSION:-0.1.0}"

cd "$ROOT"

# Build Apple Silicon and Intel separately (works without Xcode), then merge into one universal binary.
BIN="$ROOT/.build/Fingers-universal"
for TRIPLE in arm64-apple-macosx13.0 x86_64-apple-macosx13.0; do
    swift build -c release --triple "$TRIPLE"
done
lipo -create -output "$BIN" \
    "$(swift build -c release --triple arm64-apple-macosx13.0 --show-bin-path)/Fingers" \
    "$(swift build -c release --triple x86_64-apple-macosx13.0 --show-bin-path)/Fingers"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Fingers"
cp "$ROOT"/Sources/Fingers/Web/* "$APP/Contents/Resources/"
swift "$ROOT/scripts/make-icon.swift" "$APP/Contents/Resources/AppIcon.icns"
sed "s/__VERSION__/$VERSION/g" "$ROOT/scripts/Info.plist" > "$APP/Contents/Info.plist"

if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
else
    codesign --force --sign - "$APP"
fi

rm -f "$ROOT/dist/Fingers.zip"
ditto -c -k --keepParent "$APP" "$ROOT/dist/Fingers.zip"

echo "Built $APP"
echo "Zipped $ROOT/dist/Fingers.zip"
