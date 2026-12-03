#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -project VRSpike.xcodeproj -scheme VRSpikeHost -configuration Debug -derivedDataPath build build

app=/Applications/VRSpikeHost.app
host="$app/Contents/MacOS/VRSpikeHost"
service="gui/$(id -u)/de.hamou.VoiceRecords.Spike.Recorder"
if [[ -x "$host" ]]; then "$host" --unregister || true; fi
launchctl bootout "$service" 2>/dev/null || true
if [[ -e "$app" ]]; then rm -rf "$app"; fi
ditto build/Build/Products/Debug/VRSpikeHost.app "$app"
"$host" --register
launchctl print "$service" | sed -n '1,30p'
