#!/bin/bash
# Assess the actual app a user gets from each container, including its ticket.
set -euo pipefail
dmg=${1:?Pass a DMG path and a ZIP path}
zip=${2:?Pass a DMG path and a ZIP path}
info="$(dirname "$0")/../Resources/Info.plist"
work=$(mktemp -d)
mounted=0
cleanup() {
  if [[ $mounted == 1 ]]; then
    hdiutil detach "$work/disk" || return 1
  fi
  rm -rf "$work"
}
trap cleanup EXIT

check_app() {
  local app=$1
  test -d "$app" && test ! -L "$app" || exit 1
  cmp "$(dirname "$info")/Freefall-LICENSE.txt" "$app/Contents/Resources/Freefall-LICENSE.txt"
  for key in CFBundleIdentifier CFBundleShortVersionString CFBundleVersion; do
    expected=$(plutil -extract "$key" raw "$info")
    actual=$(plutil -extract "$key" raw "$app/Contents/Info.plist")
    [[ "$expected" == "$actual" ]] || { echo "Unexpected $key: $actual" >&2; exit 1; }
  done
  archs=$(lipo -archs "$app/Contents/MacOS/OpenSkyDive")
  [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || { echo "Missing architecture: $archs" >&2; exit 1; }
  codesign --verify --strict --all-architectures \
    -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
  codesign --display --entitlements :- "$app" > "$work/entitlements.plist"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.device.audio-input' "$work/entitlements.plist")" == true ]] || { echo "Missing microphone entitlement" >&2; exit 1; }
  xcrun stapler validate "$app"
  spctl --assess --type execute -vv "$app"
  syspolicy_check distribution "$app"
}

mkdir "$work/disk"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/disk" "$dmg"
mounted=1
[[ "$(readlink "$work/disk/Applications")" == /Applications ]]
ditto -x -k "$zip" "$work/zip"
for folder in "$work/disk" "$work/zip"; do
  [[ -z "$(find "$folder" -iname AGENTS.md -print -quit)" ]] || exit 1
  check_app "$folder/OpenSkyDive.app"
done
diff -qr "$work/disk/OpenSkyDive.app" "$work/zip/OpenSkyDive.app"
