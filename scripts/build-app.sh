#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

swift build -c release --product MacCP

BIN="$(swift build -c release --show-bin-path)/MacCP"
APP="build/MacCP.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/MacCP"
cp Resources/Info.plist "$APP/Contents/Info.plist"

IDENTITY="${MACCP_SIGN_IDENTITY:-}"

if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning | grep "Apple Development" | head -1 | awk -F'"' '{print $2}' || true)"
fi

if [ -z "$IDENTITY" ]; then
    echo "No signing identity found. Using ad-hoc signing: macOS will forget privacy grants after every rebuild." >&2
    IDENTITY="-"
fi

codesign --force --options runtime --entitlements Resources/MacCP.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "Built $APP signed as: $IDENTITY"

if [ "${1:-}" = "--install" ]; then
    DEST="$HOME/Applications/MacCP.app"

    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"

    echo "Installed $DEST"
fi
