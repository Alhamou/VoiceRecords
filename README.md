# VoiceRecords

Press **Start Recording** in the Now panel or waveform menu to record your Mac’s output and selected microphone. Pause releases both devices. Resume continues the same recording, and Stop saves a single mixed AAC file. Closing the library leaves an active recording running. Everything stays on your Mac.

The agent starts idle at login. It can resume an open recording after a same-boot agent restart. After a reboot it finalizes the interrupted recording and waits for Start. The macOS privacy indicators appear while their respective sources are in use.

## Library and storage

Select a recording to play it, drag across its waveform, edit its title, or export a copy. Star recordings to protect them from automatic retention. The default library is in `~/Music/VoiceRecords`. Settings controls the folder, retention, excluded apps, microphone selection, and final quality. Balanced records mono at 48 kHz and 64 kbps (about 29 MB per hour). Small uses 48 kbps mono and High uses 128 kbps stereo.

While recording, the agent saves separate mic and system parts. It keeps recoverable raw files until it verifies the final mix. If compression fails, the player can use the raw parts and the agent retries on its next launch.

## Build and test

Use Xcode 27, XcodeGen, and an Apple Development identity for team `9YQSNGHYX6`. The deployment target is macOS 15.

```sh
(cd Packages/RecorderCore && swift test)
xcodegen generate
xcodebuild -project VoiceRecords.xcodeproj -scheme VoiceRecords -configuration Debug -derivedDataPath build build
```

For live testing, `./scripts/install-dev.sh` installs the development app and registers its agent. Approve VoiceRecords in System Settings → General → Login Items & Extensions if prompted. Onboarding requests microphone access. The first recording requests system audio access. The installed executable accepts `--status` and `--xpc-status` for service and recorder diagnostics.

## Developer ID release

Install the team’s Developer ID Application certificate and private key. Store notarization credentials once in the login keychain. The following command prompts for the account details and app-specific password.

```sh
xcrun notarytool store-credentials VoiceRecords
```

Run `./scripts/release.sh` to build and verify both signed bundles, submit the zip with the VoiceRecords profile, staple the accepted ticket, and create `dist/VoiceRecords-<version>.zip`.

See [the architecture and live acceptance checklist](PLAN.md) and [the capture spike results](docs/spike.md).
