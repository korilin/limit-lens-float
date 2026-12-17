#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(python3 scripts/version.py)
name="LimitLens Float"
app="${1:-dist/$name.app}"
file="LimitLens-Float-$version-macOS-arm64.dmg"
mkdir -p dist
tmp=$(mktemp -d "$PWD/dist/.dmg.XXXXXXXX")
mounted=false
cleanup() {
  if $mounted; then hdiutil detach "$tmp/volume" || return 1; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

verify_app() {
  local bundle="$1"
  test "$(plutil -extract CFBundleShortVersionString raw "$bundle/Contents/Info.plist")" = "$version"
  test "$(lipo -archs "$bundle/Contents/MacOS/Lens")" = arm64
  local requirement='identifier "com.korilin.limit-lens-float"'
  if [[ -n "${SIGNING_IDENTITY:-}" ]]; then
    [[ "$SIGNING_IDENTITY" =~ ^[a-fA-F0-9]{40}$ ]]
    requirement+=" and certificate leaf = H\"$SIGNING_IDENTITY\""
  fi
  codesign --verify --strict -R="$requirement" "$bundle"
}

verify_app "$app"
mkdir "$tmp/source" "$tmp/volume"
ditto "$app" "$tmp/source/$name.app"
ln -s /Applications "$tmp/source/Applications"
hdiutil create -quiet -volname "$name" -fs HFS+ -format UDZO -srcfolder "$tmp/source" "$tmp/$file"
hdiutil verify -quiet "$tmp/$file"
hdiutil attach -readonly -nobrowse -mountpoint "$tmp/volume" "$tmp/$file" >/dev/null
mounted=true
test "$(readlink "$tmp/volume/Applications")" = /Applications
verify_app "$tmp/volume/$name.app"
hdiutil detach "$tmp/volume" -quiet
mounted=false
(cd "$tmp" && shasum -a 256 "$file" > "$file.sha256")
mv "$tmp/$file" "$tmp/$file.sha256" dist/
echo "dist/$file"
