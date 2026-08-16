#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h}"
BUILD_DIR="$ROOT/.build/release"
APP_DIR="$ROOT/dist/网易云音频焦点.app"

cd "$ROOT"
swift build -c release

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BUILD_DIR/CloudMusicFocus" "$APP_DIR/Contents/MacOS/CloudMusicFocus"
cp "$ROOT/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"

# Signing.
#
# Default is ad-hoc ("-"), which works out of the box but changes the app's
# fingerprint every build, so macOS re-asks for the "系统音频录音 / 辅助功能"
# permissions after each rebuild.
#
# To keep the granted permissions across rebuilds, sign with a STABLE identity:
#   export CMF_SIGN_IDENTITY="Your Code Signing Identity"
#   export CMF_SIGN_KEYCHAIN="$HOME/Library/Keychains/your.keychain-db"  # optional
# A self-signed code-signing certificate is enough — it does not need to be
# trusted; TCC only needs the signature to stay the same across builds.
SIGN_IDENTITY="${CMF_SIGN_IDENTITY:--}"
SIGN_KEYCHAIN="${CMF_SIGN_KEYCHAIN:-}"

if [ "$SIGN_IDENTITY" = "-" ]; then
  codesign --force --deep --sign - "$APP_DIR"
elif [ -n "$SIGN_KEYCHAIN" ]; then
  codesign --force --deep --sign "$SIGN_IDENTITY" --keychain "$SIGN_KEYCHAIN" "$APP_DIR"
else
  codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DIR"
fi

echo "$APP_DIR"
