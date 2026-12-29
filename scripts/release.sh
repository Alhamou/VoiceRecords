#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -project VoiceRecords.xcodeproj -scheme VoiceRecords -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/release \
  CODE_SIGN_STYLE=Manual 'CODE_SIGN_IDENTITY=Developer ID Application' DEVELOPMENT_TEAM=9YQSNGHYX6 \
  ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp build

app=build/release/Build/Products/Release/VoiceRecords.app
codesign --verify --deep --strict --verbose=2 "$app"
for bundle in "$app" "$app/Contents/Library/LoginItems/VoiceRecordsRecorder.app"; do
  icon=$(plutil -extract CFBundleIconFile raw "$bundle/Contents/Info.plist" 2>/dev/null || true)
  if [[ -z "$icon" || ! -s "$bundle/Contents/Resources/${icon%.icns}.icns" ]]; then
    echo "error: $bundle is missing its app icon" >&2; exit 1
  fi
  signature=$(codesign -dv --verbose=4 "$bundle" 2>&1)
  grep -q '^TeamIdentifier=9YQSNGHYX6$' <<<"$signature"
  grep -q '^Authority=Developer ID Application:' <<<"$signature"
  grep -q 'flags=.*runtime' <<<"$signature"
  if codesign -d --entitlements - "$bundle" 2>/dev/null | grep -q get-task-allow; then
    echo "error: $bundle still has get-task-allow (Apple rejects it)" >&2; exit 1
  fi
done
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
mkdir -p dist
work=$(mktemp -d dist/.release.XXXXXX)
trap 'rm -rf "$work"' EXIT
ditto -c -k --keepParent "$app" "$work/submission.zip"
xcrun notarytool submit "$work/submission.zip" --keychain-profile "${NOTARY_PROFILE:-nadhif-notary}" --wait --output-format plist > "$work/result.plist"
status=$(/usr/libexec/PlistBuddy -c 'Print status' "$work/result.plist")
if [[ "$status" != Accepted ]]; then
  cat "$work/result.plist" >&2
  exit 1
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
ditto -c -k --keepParent "$app" "$work/stapled.zip"
mv "$work/stapled.zip" "dist/VoiceRecords-$version.zip"
# DMG like Nadhif: app + /Applications link, signed, notarized and stapled.
stage="$work/dmg"; mkdir -p "$stage"
ditto "$app" "$stage/VoiceRecords.app"
ln -s /Applications "$stage/Applications"
dmg="dist/VoiceRecords-$version.dmg"
hdiutil create -volname "VoiceRecords $version" -srcfolder "$stage" -ov -format UDZO -quiet "$dmg"
identity=$(security find-identity -v -p codesigning | grep -F "Developer ID Application" | grep 9YQSNGHYX6 | awk '{print $2}' | head -1)
codesign --sign "$identity" --timestamp "$dmg"
xcrun notarytool submit "$dmg" --keychain-profile "${NOTARY_PROFILE:-nadhif-notary}" --wait
xcrun stapler staple "$dmg"
spctl -a -t open --context context:primary-signature -vv "$dmg"
echo "Packaged dist/VoiceRecords-$version.zip and $dmg"
