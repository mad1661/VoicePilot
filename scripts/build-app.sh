#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="VoicePilot"
APP_DIR="$ROOT/dist/$APP_NAME.app"

echo "Building Release binaries…"
swift build -c release --product VoicePilotApp
swift build -c release --product voicepilot-mcp

BIN_DIR=$(swift build -c release --show-bin-path)
BIN_APP="$BIN_DIR/VoicePilotApp"
BIN_MCP="$BIN_DIR/voicepilot-mcp"
if [[ ! -x "$BIN_APP" ]]; then
  echo "VoicePilotApp binary not found after build" >&2
  exit 1
fi

mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
mkdir -p "$APP_DIR/Contents/Resources/Catalog"
cp "$ROOT/Sources/VoicePilotMac/Catalog/"* "$APP_DIR/Contents/Resources/Catalog/"
rm -rf "$APP_DIR/Contents/Resources/WeSpeakerCAMPP.mlmodelc"
if [[ -d "$ROOT/Sources/VoicePilotMac/Models/WeSpeakerCAMPP.mlmodelc" ]]; then
  cp -R "$ROOT/Sources/VoicePilotMac/Models/WeSpeakerCAMPP.mlmodelc" "$APP_DIR/Contents/Resources/WeSpeakerCAMPP.mlmodelc"
else
  echo "Note: WeSpeakerCAMPP.mlmodelc not found; Neural Voice ID will fall back to the acoustic scorer."
  echo "      Build it with: python3 scripts/export-speaker-model.py"
fi
cp "$ROOT/Sources/VoicePilotApp/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$BIN_APP" "$APP_DIR/Contents/MacOS/$APP_NAME"
if [[ -x "$BIN_MCP" ]]; then
  cp "$BIN_MCP" "$APP_DIR/Contents/MacOS/voicepilot-mcp"
fi
chmod +x "$APP_DIR/Contents/MacOS/$APP_NAME"

ICON_DIR=$(mktemp -d "$ROOT/.build/icons.XXXXXXXX")/VoicePilot.iconset
mkdir -p "$ICON_DIR"
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((size * scale))
    suffix=""
    if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
    sips -z "$px" "$px" "$ROOT/Sources/VoicePilotApp/Resources/VoicePilot.png" \
      --out "$ICON_DIR/icon_${size}x${size}${suffix}.png" >/dev/null
  done
done
iconutil -c icns "$ICON_DIR" -o "$APP_DIR/Contents/Resources/VoicePilot.icns"

# Preserve existing Accessibility and Keychain trust. Fail the build if signing fails.
# Signing identity: set VOICEPILOT_SIGN_IDENTITY to override. Otherwise use the first
# "Apple Development" identity in the keychain, falling back to ad-hoc ("-") signing.
# Note: ad-hoc signing can make macOS drop previously granted Accessibility permission.
if [[ -n "${VOICEPILOT_SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="${VOICEPILOT_SIGN_IDENTITY}"
else
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)"
  SIGN_IDENTITY="${SIGN_IDENTITY:--}"
fi
echo "Signing with: ${SIGN_IDENTITY}"
codesign --force --deep --sign "${SIGN_IDENTITY}" --identifier com.voicepilot.app "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "Built $APP_DIR"
echo "Open with: open \"$APP_DIR\""
