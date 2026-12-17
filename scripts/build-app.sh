#!/bin/bash
# Builds a universal (Apple Silicon + Intel) DiskLens.app into ./build and signs it.
# Usage: scripts/build-app.sh            (set CODESIGN_IDENTITY to override; "-" = ad-hoc)
#        NATIVE_ONLY=1 scripts/build-app.sh   (faster: this Mac's architecture only)
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "${NATIVE_ONLY:-0}" = "1" ]; then
  swift build -c release --product DiskLens
  BIN="$(swift build -c release --show-bin-path)/DiskLens"
else
  swift build -c release --product DiskLens --arch arm64 --arch x86_64
  BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/DiskLens"
fi
APP="build/DiskLens.app"

[ -f build/AppIcon.icns ] || swift scripts/make-icon.swift build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DiskLens"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Tells the Shortcuts app which actions DiskLens has. Xcode does this for its own projects; a Swift package needs it done by hand.
XC="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain"
if [ -x "$XC/usr/bin/appintentsmetadataprocessor" ]; then
  TMP="$(mktemp -d)"
  SDK="$(xcrun --sdk macosx --show-sdk-path)"
  TARGET="$(uname -m)-apple-macos14.0"
  # A quick build for this Mac provides the DiskLensCore module to compile against.
  swift build --target DiskLensCore >/dev/null
  BIN="$(swift build --show-bin-path)"
  MAP="$BIN/DiskLensHealth.build/module.modulemap"
  [ -f "$MAP" ] || MAP="Sources/DiskLensHealth/include/module.modulemap"
  plutil -extract constValueProtocols json -o "$TMP/protocols.json" "$XC/usr/share/swift/SwiftConstantValues/AppIntents.json"
  xcrun swiftc -parse-as-library -wmo -module-name DiskLensApp -target "$TARGET" -sdk "$SDK" -I "$BIN/Modules" -I Sources/DiskLensHealth/include -Xcc -fmodule-map-file="$MAP" \
    -emit-const-values-path "$TMP/Intents.swiftconstvalues" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "$TMP/protocols.json" \
    -c Sources/DiskLensApp/Intents.swift -o "$TMP/Intents.o"
  echo "$PWD/Sources/DiskLensApp/Intents.swift" > "$TMP/sources"
  echo "$TMP/Intents.swiftconstvalues" > "$TMP/constants"
  xcrun appintentsmetadataprocessor --output "$APP/Contents/Resources" --toolchain-dir "$XC" --module-name DiskLensApp \
    --sdk-root "$SDK" --xcode-version "$(xcodebuild -version | awk '/Build version/ { print $3 }')" --platform-family macOS \
    --deployment-target 14.0 --target-triple "$TARGET" --source-file-list "$TMP/sources" --swift-const-vals-list "$TMP/constants" --force > "$TMP/log" 2>&1 \
    || { cat "$TMP/log"; exit 1; }
  [ -d "$APP/Contents/Resources/Metadata.appintents" ] || { echo "Shortcuts actions are missing"; cat "$TMP/log"; exit 1; }
  rm -rf "$TMP"
else
  echo "Note: built without Shortcuts actions (they need the full Xcode)."
fi

IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')}"
codesign --force --options runtime --timestamp=none --entitlements Resources/DiskLens.entitlements --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/DiskLens"), signed: ${IDENTITY:-ad-hoc})"
