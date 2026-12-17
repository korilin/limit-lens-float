#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(python3 scripts/version.py)
swift build -c release
mkdir -p dist
stage=$(mktemp -d dist/.build.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
app="$stage/LimitLens Float.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp .build/release/Lens "$app/Contents/MacOS/Lens"
swift scripts/icon.swift
iconutil -c icns .build/Lens.iconset -o "$app/Contents/Resources/Lens.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Lens</string>
<key>CFBundleIdentifier</key><string>com.korilin.limit-lens-float</string>
<key>CFBundleName</key><string>LimitLens Float</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>CFBundleIconFile</key><string>Lens</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
signing="$HOME/Library/Application Support/LimitLens Float/Signing"
if [[ "${1:-}" == "--adhoc" || ( ! -d "$signing" && -z "${GITHUB_ACTIONS:-}" ) ]]; then
  codesign --force --sign - "$app"
else
  ./scripts/sign-app.sh "$app"
fi
codesign --verify --strict "$app"
output="dist/LimitLens Float.app"
if [[ -d "$output" ]]; then mv "$output" "$stage/previous.app"; fi
if ! mv "$app" "$output"; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$output"; fi
  exit 1
fi
echo "$output"
