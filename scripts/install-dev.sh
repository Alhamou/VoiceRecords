#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate
xcodebuild -project VoiceRecords.xcodeproj -scheme VoiceRecords -configuration Debug -derivedDataPath build build

app=/Applications/VoiceRecords.app
host="$app/Contents/MacOS/VoiceRecords"
service="gui/$(id -u)/de.hamou.VoiceRecords.Recorder"
if [[ -x "$host" ]]; then
    case "$("$host" --status)" in
        enabled|requiresApproval) "$host" --unregister ;;
    esac
fi
launchctl bootout "$service" 2>/dev/null || true
if [[ -e "$app" ]]; then rm -rf "$app"; fi
ditto build/Build/Products/Debug/VoiceRecords.app "$app"
registration=$("$host" --register)
echo "$registration"
if [[ "$registration" == requiresApproval ]]; then
    echo "Enable VoiceRecords in System Settings > General > Login Items & Extensions."
fi
launchctl print "$service" | sed -n '1,30p'
