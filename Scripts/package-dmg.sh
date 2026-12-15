#!/bin/bash
# Keep ad-hoc test builds separate from releases with a notarized app.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
name="OpenSkyDive-$version"
case "${1:-}" in
  "") out=.build/dist/local ;;
  --notarize)
    out=.build/dist/notarized
    if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
      export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    fi
    xcodebuild -version
    ;;
  *) echo "Usage: $0 [--notarize]" >&2; exit 2 ;;
esac
mkdir -p "$out"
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
cp Resources/Pilot.icns LICENSE Resources/Freefall-LICENSE.txt "$app/Contents/Resources/"
codesign --force --sign - --options runtime --entitlements Resources/Distribution.entitlements "$app"
codesign --verify --strict --all-architectures "$app"
if [[ "$out" == .build/dist/notarized ]]; then
  python3 Scripts/notarize.py "$app" "$work/export"
  mv "$app" "$work/unsigned.app"
  mv "$work/export/OpenSkyDive.app" "$app"
  ditto -c -k --keepParent --sequesterRsrc "$app" "$work/$name.zip"
fi
ln -s /Applications "$work/image/Applications"
hdiutil create -quiet -volname "OpenSkyDive $version" -srcfolder "$work/image" \
  -fs HFS+ -format UDZO "$work/$name.dmg"
hdiutil verify -quiet "$work/$name.dmg"
if [[ "$out" == .build/dist/notarized ]]; then
  bash Scripts/verify-release.sh "$work/$name.dmg" "$work/$name.zip"
fi
for artifact in "$work/$name".*; do
  file=$(basename "$artifact")
  (cd "$work" && shasum -a 256 "$file" > "$file.sha256")
  mv "$artifact" "$artifact.sha256" "$out/"
  cat "$out/$file.sha256"
done
