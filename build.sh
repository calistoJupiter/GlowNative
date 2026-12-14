#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    echo "Run this script on an Apple Silicon Mac in a native ARM64 Terminal." >&2
    exit 1
fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Install Xcode Command Line Tools first: xcode-select --install" >&2
    exit 1
fi
SDK="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p build
echo "Running protocol tests..."
xcrun swiftc -sdk "$SDK" -target arm64-apple-macos14.0 Sources/Protocol.swift Sources/DeviceLayout.swift Sources/USBRecoveryPolicy.swift Sources/VividColor.swift Tests/ProtocolTests.swift -o build/protocol-tests
./build/protocol-tests

APP="build/GlowNative.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cmp -s Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" >/dev/null
echo "Compiling the native ARM64 app..."
xcrun swiftc -swift-version 5 -O -sdk "$SDK" -target arm64-apple-macos14.0 \
    Sources/*.swift -o "$APP/Contents/MacOS/GlowNative" \
    -framework SwiftUI -framework AppKit -framework IOKit -framework CoreGraphics -framework ScreenCaptureKit
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
ARCH="$(lipo -archs "$APP/Contents/MacOS/GlowNative")"
[[ "$ARCH" == arm64 ]] || { echo "Unexpected architecture: $ARCH" >&2; exit 1; }
echo "Verified architecture: $ARCH"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/GlowNative.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname GlowNative -srcfolder "$STAGE" -format UDZO -ov build/GlowNative-arm64.dmg
echo "Built: $(pwd)/build/GlowNative-arm64.dmg"
