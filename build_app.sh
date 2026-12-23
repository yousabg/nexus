#!/bin/bash
# Builds Nexus and assembles a runnable Nexus.app in this folder.
# Pass --install to also copy it to /Applications.
# NEXUS_UNIVERSAL=1 builds for both Apple silicon and Intel (used for releases).
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Nexus"
BIN_NAME="Nexus"          # SPM executable target name
HELPER_NAME="nexus-mcp"
BUNDLE_ID="${NEXUS_BUNDLE_ID:-com.nexusagents.nexus}"
CONFIG="release"

echo "==> Building ($CONFIG)…"
ARCHS=()
if [ "${NEXUS_UNIVERSAL:-0}" = "1" ]; then ARCHS=(--arch arm64 --arch x86_64); fi
swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"}

BIN_DIR="$(swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"
APP_DIR="$APP_NAME.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"

echo "==> Assembling ${APP_DIR}…"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"
cp "$BIN_DIR/$BIN_NAME" "$MACOS_DIR/$APP_NAME"

# Bundle the MCP relay next to the main executable.
cp "$BIN_DIR/$HELPER_NAME" "$MACOS_DIR/$HELPER_NAME"

# Bundle web resources (markdown + syntax highlighting for the file viewer).
mkdir -p "$APP_DIR/Contents/Resources"
cp -R Resources/* LICENSE THIRD_PARTY_NOTICES.md "$APP_DIR/Contents/Resources/"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.1</string>
    <key>CFBundleVersion</key><string>2</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>CFBundleIconFile</key><string>Nexus</string>
</dict>
</plist>
PLIST

# Signing. Set NEXUS_SIGN_ID to a code-signing identity in your keychain so macOS
# remembers file-access grants between builds; otherwise the app is ad-hoc signed.
SIGN_ID="${NEXUS_SIGN_ID:--}"
codesign --force --deep --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$APP_DIR"
codesign --verify --deep "$APP_DIR"
echo "==> Signed with '${SIGN_ID}'."

if [ "${1:-}" != "--install" ]; then
    echo "==> Done: $(pwd)/$APP_DIR"
    echo "    Open it from there, or run ./build_app.sh --install to copy it to /Applications."
    exit 0
fi

INSTALL_DIR="/Applications/$APP_NAME.app"

# Never replace the bundle while it's running: that would pull the binary and
# resources out from under live agent sessions.
if pgrep -f "$INSTALL_DIR/Contents/MacOS/$BIN_NAME" >/dev/null 2>&1; then
    echo "==> Not installed: $APP_NAME is running. Quit it and run this again." >&2
    exit 1
fi

# Don't overwrite some other app that happens to have the same name.
if [ -d "$INSTALL_DIR" ]; then
    EXISTING="$(defaults read "$INSTALL_DIR/Contents/Info" CFBundleIdentifier 2>/dev/null || true)"
    if [ "$EXISTING" != "$BUNDLE_ID" ]; then
        echo "==> Not installed: $INSTALL_DIR is a different app ($EXISTING)." >&2
        exit 1
    fi
fi

rm -rf "$INSTALL_DIR"
cp -R "$APP_DIR" "$INSTALL_DIR"
echo "==> Installed: $INSTALL_DIR"
