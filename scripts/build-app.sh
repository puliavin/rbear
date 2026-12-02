#!/bin/bash
# Builds RBear.app (menu bar app + bundled helper daemon) and installs it to
# /Applications. Usage: scripts/build-app.sh [--no-install]
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(sed -n 's/.*version = "\(.*\)".*/\1/p' Sources/RBearCore/Paths.swift)"
OUT=".build/app/RBear.app"

echo "==> Building release binaries ($VERSION)"
swift build -c release --product RBear
swift build -c release --product rbeard
BIN="$(swift build -c release --show-bin-path)"

echo "==> Assembling $OUT"
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN/RBear" "$OUT/Contents/MacOS/RBear"
cp "$BIN/rbeard" "$OUT/Contents/Resources/rbeard"
cp rbear-off Resources/install.sh "$OUT/Contents/Resources/"
chmod 755 "$OUT/Contents/Resources/"{rbeard,rbear-off,install.sh}

ICONTMP="$(mktemp -d)"
swift scripts/make-icon.swift "$ICONTMP/AppIcon.icns" >/dev/null || { echo "icon generation failed"; exit 1; }
cp "$ICONTMP/AppIcon.icns" "$OUT/Contents/Resources/AppIcon.icns"
rm -rf "$ICONTMP"

cat > "$OUT/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.rbear.app</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleDevelopmentRegion</key><string>ru</string>
    <key>CFBundleName</key><string>RBear</string>
    <key>CFBundleDisplayName</key><string>RBear</string>
    <key>CFBundleExecutable</key><string>RBear</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PL

echo "==> Signing (ad-hoc)"
codesign --force --sign - "$OUT/Contents/Resources/rbeard"
codesign --force --sign - "$OUT"
codesign --verify --strict "$OUT"

if [[ "${1:-}" != "--no-install" ]]; then
    echo "==> Installing to /Applications/RBear.app"
    pkill -x RBear 2>/dev/null || true
    rm -rf /Applications/RBear.app
    cp -R "$OUT" /Applications/RBear.app
    echo "Done. Open it: open /Applications/RBear.app"
else
    echo "Done: $OUT"
fi
