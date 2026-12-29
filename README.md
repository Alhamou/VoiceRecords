# VoiceRecords

Press **Start Recording** in the Now panel or menu bar to record your Mac’s output and selected microphone. Pause releases both devices. Resume continues the same recording, and Stop saves system audio and microphone audio as separate AAC tracks in `recording.m4a`. Closing the library leaves an active recording running. Everything stays on your Mac.

The agent starts idle at login. It can resume an open recording after a same-boot agent restart. After a reboot it finalizes the interrupted recording and waits for Start. The macOS privacy indicators appear while their respective sources are in use.

The menu bar icon is blue while idle, red while recording and amber with pause bars when paused. In **Settings → Menu Bar**, choose Signal, Microphone or Disc. The Dock icon stays red. In Now, choose a microphone below the timer. Press **⌘R** to start, **Space** to pause or resume, and **⇧⌘R** to stop and save.

## Library and storage

Press **⌘F** to find recordings by title, date, time or app. The star at the bottom of the sidebar filters the list to favorites. The star in the top toolbar changes the selected recording’s favorite status. Click the information button to see the full recording details. Press **Space** to play or pause a selected recording. The speed menu on the right offers 1×, 1.5× and 2× playback.

Select a recording to play it, drag across its waveform, edit its title, or adjust each track’s volume and on/off switch. The export menu saves both sources mixed together or either source alone. Older mixed recordings still play and export. Star recordings to protect them from automatic retention. The default library is in `~/Music/VoiceRecords`. Settings controls the folder, retention, excluded apps, microphone selection, and final quality. All tracks use 48 kHz. Balanced uses 48 kbps per mono track (about 43 MB per hour for both). Small uses 32 kbps per mono track. High uses 96 kbps stereo for system audio and 64 kbps mono for the microphone. Exports use one 64 kbps mono AAC track, or 128 kbps stereo for High recordings.

To remove a section from a finished recording, click **Edit** in the toolbar or press **⌘E**. Drag across the waveform or adjust the red handles. Click **Zoom to Selection** to see both edges in detail. Scroll vertically with a mouse or pinch on a trackpad over the waveform to zoom around the pointer. Swipe horizontally to pan without changing the selection. With Smart Zoom enabled, double-tap to switch between 4× and the full recording. The magnifying glasses, slider and arrows also control the visible interval. Click the zoom factor to see the entire recording again. While zoomed in, Start and End adjust by 0.01 seconds per step. **Play Selection** plays only the marked section. **Preview After Cut** plays the result in memory, starting up to three seconds before the cut and continuing to the end. The cursor skips the marked section on the original waveform. Use the regular playback controls to pause, resume, change speed or skip through the result. **Stop Preview** returns to the original position. Changing the selection also stops the preview. Choose Remove and confirm to cut that interval from every track, including muted tracks. VoiceRecords verifies the new AAC file before switching the library entry to it and moving the previous audio file to the Trash. Cancel leaves the original unchanged.

While recording, the agent saves separate mic and system parts. It keeps recoverable raw files until it verifies each final track. If compression fails, the player can use the raw parts and the agent retries on its next launch.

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
