#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
app="dist/LimitLens Float.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp .build/release/Lens "$app/Contents/MacOS/Lens"
swift scripts/icon.swift
iconutil -c icns .build/Lens.iconset -o "$app/Contents/Resources/Lens.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Lens</string>
<key>CFBundleIdentifier</key><string>com.korilin.limit-lens-float</string>
<key>CFBundleName</key><string>LimitLens Float</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.3.0</string>
<key>CFBundleVersion</key><string>7</string>
<key>CFBundleIconFile</key><string>Lens</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$app"
