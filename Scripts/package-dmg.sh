#!/bin/bash
# Build an ad-hoc signed universal app from an explicit list of bundle files.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
name="OpenSkyDive-$version.dmg"
mkdir -p .build/dist
work=$(mktemp -d "$PWD/.build/package.XXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/image/OpenSkyDive.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
flags=(-c release --arch arm64 --arch x86_64)
swift build "${flags[@]}"
bin="$app/Contents/MacOS/OpenSkyDive"
cp "$(swift build "${flags[@]}" --show-bin-path)/OpenSkyDive" "$bin"
archs=$(lipo -archs "$bin")
[[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || { echo "Missing architecture: $archs" >&2; exit 1; }
strip -S "$bin"
cp Resources/Info.plist "$app/Contents/"
cp Resources/Pilot.icns LICENSE "$app/Contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --strict --all-architectures "$app"
ln -s /Applications "$work/image/Applications"
hdiutil create -quiet -volname "OpenSkyDive $version" -srcfolder "$work/image" \
  -fs HFS+ -format UDZO "$work/$name"
hdiutil verify -quiet "$work/$name"
mv "$work/$name" .build/dist/
cd .build/dist
shasum -a 256 "$name" > "$name.sha256"
cat "$name.sha256"
