#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
BUILD_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$BUILD_DIR/ChatFrame.app"
APP_VERSION="${CHATFRAME_VERSION:-1.3.6}"
APP_BUILD="${CHATFRAME_BUILD:-8}"

echo "🔨 Building ChatFrame ($CONFIG)..."
cd "$ROOT_DIR"
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/ChatFrame"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "❌ Binary not found at $BIN_PATH"
    exit 1
fi

echo "📦 Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/ChatFrame"
chmod +x "$APP_BUNDLE/Contents/MacOS/ChatFrame"

# Compile native macOS Liquid Glass .icon bundle via actool (Xcode 26+),
# gracefully falling back to Scripts/generate_icon.swift on older Xcode toolchains.
ICON_BUNDLE="$ROOT_DIR/Resources/AppIcon.icon"
ICON_COMPILED=0
if [[ -d "$ICON_BUNDLE" ]] && xcrun --find actool >/dev/null 2>&1; then
    echo "✨ Compiling native Liquid Glass AppIcon.icon via actool..."
    if xcrun actool "$ICON_BUNDLE" \
        --compile "$APP_BUNDLE/Contents/Resources" \
        --output-format human-readable-text \
        --notices --warnings --errors \
        --output-partial-info-plist "$BUILD_DIR/icon-partial.plist" \
        --app-icon AppIcon \
        --include-all-app-icons \
        --enable-on-demand-resources NO \
        --development-region en \
        --target-device mac \
        --minimum-deployment-target 14.0 \
        --platform macosx; then
        if [[ -f "$APP_BUNDLE/Contents/Resources/Assets.car" || -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ]]; then
            ICON_COMPILED=1
        else
            echo "⚠️ actool exited 0 but produced no icon files (Xcode < 26); falling back to generate_icon.swift..."
        fi
    else
        echo "⚠️ actool could not compile .icon bundle on this Xcode; falling back to generate_icon.swift..."
    fi
    rm -f "$BUILD_DIR/icon-partial.plist"
fi

if [[ "$ICON_COMPILED" -eq 0 ]]; then
    ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
    swift "$ROOT_DIR/Scripts/generate_icon.swift" "$ICONSET_DIR"
    iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
    rm -rf "$ICONSET_DIR"
fi

if [[ ! -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" && ! -f "$APP_BUNDLE/Contents/Resources/Assets.car" ]]; then
    echo "❌ Failed to compile or generate app icon in $APP_BUNDLE/Contents/Resources"
    exit 1
fi

ICON_NAME_PLIST=""
if [[ -f "$APP_BUNDLE/Contents/Resources/Assets.car" ]]; then
    ICON_NAME_PLIST="    <key>CFBundleIconName</key>
    <string>AppIcon</string>"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>ChatFrame</string>
    <key>CFBundleExecutable</key>
    <string>ChatFrame</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
${ICON_NAME_PLIST}
    <key>CFBundleIdentifier</key>
    <string>xyz.rituraj.chatframe</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ChatFrame</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Rituraj. MIT License.</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.social-networking</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSMultipleInstancesProhibited</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
EOF

echo "🔏 Ad-hoc codesigning ChatFrame.app..."
codesign --force --deep --sign - "$APP_BUNDLE"
touch "$APP_BUNDLE"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "✅ Built $APP_BUNDLE successfully!"
