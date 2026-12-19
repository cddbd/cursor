#!/bin/bash
# Build ChengduoWidget.appex on macOS (GitHub Actions runner).
# No Xcode project: swiftc straight against the iPhoneOS SDK.
# Output: dist/ChengduoWidget.appex.zip + base64 chunks under built/
# (committed back by the workflow so the Linux build machine can
# fetch the appex through the GitHub API without an Actions token).
set -euo pipefail
cd "$(dirname "$0")"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
echo "SDK: $SDK"
swiftc --version

APPEX="dist/ChengduoWidget.appex"
rm -rf dist built
mkdir -p "$APPEX" built

swiftc \
  -target arm64-apple-ios15.0 \
  -sdk "$SDK" \
  -parse-as-library \
  -application-extension \
  -O \
  -framework WidgetKit \
  -framework SwiftUI \
  -framework Foundation \
  ChengduoWidget/ChengduoWidget.swift \
  -o "$APPEX/ChengduoWidget"

cp ChengduoWidget/Info.plist "$APPEX/Info.plist"
chmod +x "$APPEX/ChengduoWidget"
file "$APPEX/ChengduoWidget"
# LC_BUILD_VERSION sdk stamp: the runner SDK is current; keep the
# appex deployment target at iOS 15 to match the main app.
xcrun vtool -show-build "$APPEX/ChengduoWidget" || true

(cd dist && zip -qr ChengduoWidget.appex.zip ChengduoWidget.appex)
shasum -a 256 dist/ChengduoWidget.appex.zip | tee built/sha256.txt
ls -lh dist/ChengduoWidget.appex.zip

# Base64 chunks (180KB each) for API retrieval.
base64 -i dist/ChengduoWidget.appex.zip | tr -d '\n' > /tmp/appex.b64
split -b 180000 /tmp/appex.b64 built/chunk-
ls -l built/
