<p align="center"><img src="Resources/Assets.xcassets/VoiceRecordsIcon.appiconset/icon_256x256.png" width="128" alt="VoiceRecords icon"></p>

<h1 align="center">VoiceRecords</h1>
<p align="center">Record your Mac and microphone on separate tracks. Preview cuts before saving them.</p>
<p align="center"><a href="https://github.com/Alhamou/VoiceRecords/releases/latest"><b>Download for macOS</b></a> · <a href="LICENSE">MIT license</a></p>

![The VoiceRecords library with a sample podcast waveform and two volume sliders](docs/screenshots/library.png)

*All screenshots use a demo library and simulated recording data.*

## Install

VoiceRecords runs on macOS 15 or later on Apple silicon and Intel Macs. Open the [latest disk image](https://github.com/Alhamou/VoiceRecords/releases/latest) and drag VoiceRecords into Applications. If you are updating, finish any recording and quit the app first.

Open VoiceRecords from Applications and follow the setup prompts. Allow the background recorder, microphone and system audio capture when macOS asks. Make sure everyone involved agrees before recording a conversation.

## Record

Press **Start Recording** in the Now panel or menu bar to record your Mac’s output and selected microphone. Pause releases both devices. Resume continues the same recording, and Stop saves system audio and microphone audio as separate AAC tracks in `recording.m4a`. Closing the library leaves an active recording running. Everything stays on your Mac.

The agent starts idle at login. It can resume an open recording after a same-boot agent restart. After a reboot it finalizes the interrupted recording and waits for Start. The macOS privacy indicators appear while their respective sources are in use.

The menu bar icon is blue while idle, red while recording and amber with pause bars when paused. In **Settings → Menu Bar**, choose Signal, Microphone or Disc. The Dock icon stays red. In Now, choose a microphone below the timer. Press **⌘R** to start, **Space** to pause or resume, and **⇧⌘R** to stop and save.

![VoiceRecords showing the timer, Pause and Stop buttons and two input meters](docs/screenshots/recording.png)

## Library and storage

Press **⌘F** to find recordings by title, date, time or app. The star at the bottom of the sidebar filters the list to favorites. The star in the top toolbar changes the selected recording’s favorite status. Click the information button to see the full recording details. Press **Space** to play or pause a selected recording. The speed menu on the right offers 1×, 1.5× and 2× playback.

Select a recording to play it, drag across its waveform, edit its title, or adjust each track’s volume and on/off switch. The export menu saves both sources mixed together or either source alone. Older mixed recordings still play and export. Star recordings to protect them from automatic retention. The default library is in `~/Music/VoiceRecords`. Settings controls the folder, retention, excluded apps, microphone selection, and final quality. All tracks use 48 kHz. Balanced uses 48 kbps per mono track (about 43 MB per hour for both). Small uses 32 kbps per mono track. High uses 96 kbps stereo for system audio and 64 kbps mono for the microphone. Exports use one 64 kbps mono AAC track, or 128 kbps stereo for High recordings.

## Edit a recording

![A red selection on the waveform at 4× zoom, with Preview After Cut below it](docs/screenshots/editor.png)

Preview After Cut skips the 6.48 seconds marked in red.

1. Choose **Edit** in the toolbar or press **⌘E**. Drag across the waveform or adjust the red handles. **Play Selection** plays only the marked section.
2. Scroll vertically with a mouse or pinch on a trackpad to zoom around the pointer. Swipe horizontally to pan while keeping the selection fixed. **Zoom to Selection** shows both edges. While zoomed in, Start and End adjust in 0.01-second steps.
3. Choose **Preview After Cut** to hear the result, starting up to three seconds before the cut. The cursor skips the marked section. You can pause, change speed or skip through the preview. **Stop Preview** returns to the original position. Changing the selection also ends the preview.
4. Choose **Remove** and confirm to cut that interval from **every track**, including muted ones. VoiceRecords verifies the new AAC file before switching to it and moving the previous audio file to the Trash. Cancel leaves the original unchanged.

Click the zoom factor to see the entire recording again. With Smart Zoom enabled, a double-tap switches between 4× and the full recording. The magnifying glasses, slider and arrows also control the visible interval.

## File recovery

While recording, the agent saves separate mic and system parts. It keeps recoverable raw files until it verifies each final track. If compression fails, the player can use the raw parts and the agent retries on its next launch.

## Build and test

Use Xcode 27 and XcodeGen. The deployment target is macOS 15. The RecorderCore tests run without a signing identity. The app targets use the maintainer’s signing team by default. For your own development build, supply `DEVELOPMENT_TEAM=YOUR_TEAM_ID` to `xcodebuild` with an Apple Development identity for that team.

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

Run `NOTARY_PROFILE=VoiceRecords ./scripts/release.sh` to verify both signed bundles, notarize the app and disk image, and write a ZIP containing the stapled app and a stapled DMG to `dist/`.

See [the architecture and live acceptance checklist](PLAN.md) and [the capture spike results](docs/spike.md).

## License

VoiceRecords is available under the [MIT License](LICENSE).
