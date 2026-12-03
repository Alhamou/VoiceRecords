#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -project VoiceRecords.xcodeproj -scheme VoiceRecords -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/release \
  CODE_SIGN_STYLE=Manual 'CODE_SIGN_IDENTITY=Developer ID Application' DEVELOPMENT_TEAM=9YQSNGHYX6 \
  ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp build

app=build/release/Build/Products/Release/VoiceRecords.app
codesign --verify --deep --strict --verbose=2 "$app"
for bundle in "$app" "$app/Contents/Library/LoginItems/VoiceRecordsRecorder.app"; do
  signature=$(codesign -dv --verbose=4 "$bundle" 2>&1)
  grep -q '^TeamIdentifier=9YQSNGHYX6$' <<<"$signature"
  grep -q '^Authority=Developer ID Application:' <<<"$signature"
  grep -q 'flags=.*runtime' <<<"$signature"
done
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
mkdir -p dist
work=$(mktemp -d dist/.release.XXXXXX)
trap 'rm -rf "$work"' EXIT
ditto -c -k --keepParent "$app" "$work/submission.zip"
xcrun notarytool submit "$work/submission.zip" --keychain-profile VoiceRecords --wait --output-format plist > "$work/result.plist"
status=$(/usr/libexec/PlistBuddy -c 'Print status' "$work/result.plist")
if [[ "$status" != Accepted ]]; then
  cat "$work/result.plist" >&2
  exit 1
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
ditto -c -k --keepParent "$app" "$work/stapled.zip"
mv "$work/stapled.zip" "dist/VoiceRecords-$version.zip"
echo "Packaged dist/VoiceRecords-$version.zip"
