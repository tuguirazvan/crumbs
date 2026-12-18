#!/bin/bash
# Builds Crumbs.app into ./build — needs Xcode or the Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Crumbs"

APP="build/Crumbs.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Crumbs"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# The compiled icon. To change it, edit Resources/AppIcon.icon in Icon Composer and recompile with actool.
cp Resources/AppIcon.icns Resources/Assets.car "$APP/Contents/Resources/"

# Sign with your Apple Development certificate if you have one, so Full Disk Access survives rebuilds.
# Otherwise fall back to an ad-hoc signature, which still runs locally.
IDENTITY="$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')"
codesign --force --sign "${IDENTITY:--}" "$APP"

echo "✓ Built $APP"
echo "  Move it to /Applications:  mv build/Crumbs.app /Applications/"
