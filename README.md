# VoiceRecords

VoiceRecords is a native macOS app for keeping system audio and microphone recordings on your Mac. The Phase 1 build has a Library window and a separate menu-bar recorder that reports its idle state over XPC. Audio capture comes in Phase 2.

## Build and test

Use Xcode 27, XcodeGen, and an Apple Development identity for team `9YQSNGHYX6`. The deployment target is macOS 15.

```sh
(cd Packages/RecorderCore && swift test)
xcodegen generate
xcodebuild -project VoiceRecords.xcodeproj -scheme VoiceRecords -configuration Debug -derivedDataPath build build
```

## Install and inspect the agent

```sh
./scripts/install-dev.sh
host=/Applications/VoiceRecords.app/Contents/MacOS/VoiceRecords
"$host" --status
"$host" --xpc-status
open voicerecords://library
launchctl print "gui/$(id -u)/de.hamou.VoiceRecords.Recorder"
```

The installer replaces the installed development app and registers its launch agent. If registration reports `requiresApproval`, enable VoiceRecords in System Settings → General → Login Items & Extensions. Use the Recorder panel or the installed executable’s `--unregister` and `--register` commands to stop and start the service. The recorder owns the waveform menu item and continues running when the Library closes.

The architecture and acceptance checks are in [PLAN.md](PLAN.md). The Phase 0 capture reference lives in [Spike/](Spike/).
